import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../database/app_database.dart';
import '../../database/daos/progress_dao.dart';
import '../../models/html_text_document.dart';
import '../../models/reader_locator.dart';
import '../../models/text_cleanup_rule.dart';
import '../../models/tts_highlight.dart';
import '../../providers/ai/agent_models.dart';
import '../../providers/ai/spoiler_protection_provider.dart';
import '../../providers/book_provider.dart';
import '../../providers/book_reading_settings_provider.dart';
import '../../providers/book_source_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/note_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/reading_stats_provider.dart';
import '../../providers/search_provider.dart';
import '../../providers/text_cleanup_provider.dart';
import '../../providers/translation_provider.dart';
import '../../providers/webdav_provider.dart';
import '../../models/reading_defaults.dart';
import '../../utils/app_orientation.dart';
import '../../utils/sentence_splitter.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_background.dart';
import '../../widgets/glass_container.dart';
import '../../services/reader_passage_search.dart';
import '../../services/text_cleanup_service.dart';
import '../../services/tts_media_session.dart';
import '../../services/tts_playback_checkpoint_store.dart';
import '../../services/tts_service.dart';
import '../../services/translation_service.dart';
import '../../services/vocabulary_service.dart';
import '../../services/volume_key_service.dart';
import '../../theme/glass_page_route.dart';
import '../../theme/reader_theme.dart';
import 'auto_scroll_bar.dart';
import 'immersive_reader_shell.dart';
import 'reader_toolbar.dart';
import 'quick_settings_panel.dart';
import 'format_reader.dart';
import '../notes/note_editor.dart';
import '../notes/note_writeback_dialog.dart';
import '../settings/translation_settings_page.dart';
import '../../widgets/tts_mini_player.dart';
import '../../widgets/translation_sheet.dart';
import '../../widgets/vocabulary_lookup_sheet.dart';
import '../../utils/local_date.dart';
import '../../parsers/epub_parser.dart';
import 'chapter_transition.dart';
import 'epub_reader.dart';
import 'paged_reader.dart';
import 'pdf_reader.dart';
import 'reader_chapter_store.dart';
import 'reader_controller.dart';
import 'read_passage_sheet.dart';
import 'reader_data_loader.dart';
import 'reader_highlights.dart';
import 'reader_navigation_history.dart';
import 'reader_overlays.dart';
import 'reader_scroll_controller.dart';
import 'reader_search_sheet.dart';
import 'reader_toc_sheet.dart';
import 'reader_tts_coordinator.dart';
import 'text_cleanup_sheet.dart';
import 'txt_reader.dart';

class ReaderPage extends ConsumerStatefulWidget {
  final int bookId;
  final int? targetChapterId;
  final String? targetQuery;
  final ReaderLocator? initialLocator;

  const ReaderPage({
    super.key,
    required this.bookId,
    this.targetChapterId,
    this.targetQuery,
    this.initialLocator,
  });

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  bool _loading = true;
  String? _error;
  bool _isBookmarked = false;
  bool _exitInProgress = false;
  bool _allowPop = false;
  int _chapterTransitionDirection = 1;
  final GlobalKey _nextChapterButtonKey = GlobalKey();
  final GlobalKey _autoScrollBarKey = GlobalKey();

  final GlobalKey<PdfReaderState> _pdfReaderKey = GlobalKey();
  final PagedReaderController _pagedReaderController = PagedReaderController();
  bool _suppressTapTurnOnce = false;
  final Map<int, ReaderScrollController> _scrollControllers = {};
  Timer? _scrollDebounce;
  int _todaySecondsBuffer = 0;
  Timer? _todaySecondsFlush;
  Timer? _locatorHighlightTimer;
  int? _locatorHighlightStart;
  int? _locatorHighlightEnd;
  final ReaderNavigationHistory _navigationHistory = ReaderNavigationHistory();
  late final ReaderController _readerController;
  late final ProgressDao _progressDao;
  late final ReaderChapterStore _chapterStore;
  late final ReaderTtsCoordinator _ttsCoordinator;
  late final ActiveReadingBookTracker _activeBookTracker;

  StreamSubscription<VolumeKeyDirection>? _volumeKeySub;
  bool _volumeKeyInterceptActive = false;
  bool _appInForeground = true;

  bool _autoScrollActive = false;
  bool _autoScrollPaused = false;
  Ticker? _autoScrollTicker;
  Duration? _lastAutoScrollElapsed;
  Timer? _autoScrollPagedTimer;
  Timer? _autoScrollNextChapterTimer;

  int _currentPagedPage = 0;
  int _totalPagedPages = 0;
  int _pagedChapterIndex = -1;
  bool _syncingRemoteBook = false;

  ({
    int chapterIndex,
    String raw,
    List<TextCleanupRule> rules,
    String displayContent,
    String readableText,
  })? _cleanedChapterCache;
  List<TextCleanupRule>? _lastSyncedTtsRules;
  TextCleanupMappedResult Function(String text)? _ttsSpeechPreprocessor;

  /// 全局的方向设置，退出阅读器时交还用。
  String _appOrientation = ReadingDefaults.preferredOrientation;

  ReaderController get _controller => _readerController;
  Book? get _book => _chapterStore.book;
  List<Chapter> get _chapters => _chapterStore.chapters;
  List<String> get _chapterContents => _chapterStore.chapterContents;

  ReaderLocator? get _initialLocator {
    if (widget.initialLocator != null) return widget.initialLocator;
    if (widget.targetChapterId == null && widget.targetQuery == null) {
      return null;
    }
    return ReaderLocator(
      bookId: widget.bookId,
      chapterId: widget.targetChapterId,
      chapterPosition: widget.targetQuery == null ? 0 : null,
      query: widget.targetQuery,
    );
  }

  @override
  void initState() {
    super.initState();
    _activeBookTracker = ref.read(activeReadingBookTrackerProvider)
      ..enter(widget.bookId);
    Future.microtask(() {
      if (!mounted) return;
      try {
        unawaited(
          ref
              .read(bookSourceNewChapterBadgesProvider.notifier)
              .clearForBook(widget.bookId),
        );
      } on UnimplementedError {
        // 测试环境未注入 SharedPreferences 时静默忽略。
      }
    });
    _readerController = ref.read(readerControllerProvider(widget.bookId));
    _progressDao = ref.read(progressDaoProvider);
    _chapterStore = ReaderChapterStore(
      bookId: widget.bookId,
      bookDao: ref.read(bookDaoProvider),
      dataLoader: ref.read(readerDataLoaderProvider),
    );
    _ttsCoordinator = ReaderTtsCoordinator(
      bookId: widget.bookId,
      controller: _readerController,
      chapterStore: _chapterStore,
      ttsService: ref.read(ttsServiceProvider),
      mediaSession: ref.read(ttsMediaSessionProvider),
      checkpointStore: ref.read(ttsPlaybackCheckpointStoreProvider),
      bookTtsSettingsDao: ref.read(bookTtsSettingsDaoProvider),
      sharedPreferences: ref.read(sharedPreferencesProvider),
      isMounted: () => mounted,
      onSaveProgress: _saveProgress,
      onSwitchToChapter: _switchChapterForTts,
      onPdfJumpToPage: (index) => _pdfReaderKey.currentState?.goToPage(index),
      onRestoreChapterPosition: (chapterIndex, position) =>
          _restoreChapterPosition(chapterIndex, position),
      onContentUpdated: () {
        if (mounted) setState(() {});
      },
      onRevealScrollHighlight: (chapterIndex, start, end) =>
          _scrollControllers[chapterIndex]?.reveal(start, end),
      getScrollMetrics: (chapterIndex) {
        final sc = _scrollControllers[chapterIndex];
        if (sc == null) return null;
        return (isAtTop: sc.isAtTop, centerCharOffset: sc.centerCharOffset);
      },
      onMessage: _showTtsMessage,
      onConfirmResumeCheckpoint: _confirmResumeTtsCheckpoint,
      onShowTtsPanel: _showTtsPanel,
      getReadableText: _readableTextForTts,
      onSyncSpeechPreprocessor: () => _syncTtsPronunciationRules(
        ref.read(effectiveTtsPronunciationRulesProvider(widget.bookId)),
      ),
    )..attach();
    _syncTtsPronunciationRules(
      ref.read(effectiveTtsPronunciationRulesProvider(widget.bookId)),
    );
    WidgetsBinding.instance.addObserver(this);
    _volumeKeySub = VolumeKeyService.instance.events.listen(_handleVolumeKey);
    _controller.startReadingTimer();
    _applyReaderOrientation(ref.read(preferencesProvider));
    if (ref.read(preferencesProvider).keepScreenOn) {
      WakelockPlus.enable();
    }
    _syncVolumeKeyInterception();
    _controller.onTick = (_) {
      _todaySecondsBuffer += 1;
      // 这里原本每个 tick 都 cancel 再重建定时器，等于 debounce：连续阅读时
      // tick 每秒一次，定时器永远等不到 5 秒空档，缓冲会一直攒到退出阅读页
      // 才落盘，中途被系统杀掉整段时长就没了。改成"没有待触发的定时器才排
      // 一个"，连续阅读时每 30 秒真正写一次。
      _todaySecondsFlush ??= Timer(const Duration(seconds: 30), () {
        _todaySecondsFlush = null;
        _flushReadingSeconds();
      });
    };
    _loadData();
  }

  Future<void> _loadData() async {
    final initialLocator = _initialLocator;
    final timeline = developer.TimelineTask()
      ..start('book_open', arguments: {'book_id': widget.bookId});
    final stopwatch = Stopwatch()..start();
    try {
      timeline.instant('book_open_start');
      final dataLoader = ref.read(readerDataLoaderProvider);
      final bookReadingSettingsReady =
          ref.read(bookReadingSettingsProvider(widget.bookId).future);
      final bookNotesReady =
          ref.read(notesForBookProvider(widget.bookId).future);
      final readerData = await dataLoader.loadBook(
        widget.bookId,
        targetChapterId: initialLocator?.chapterId ?? widget.targetChapterId,
      );

      if (readerData == null) {
        timeline.finish(arguments: {
          'error': 'book_not_found',
          'elapsed_ms': stopwatch.elapsedMilliseconds,
        });
        if (mounted) {
          setState(() {
            _error = '书籍不存在';
            _loading = false;
          });
        }
        return;
      }
      await bookReadingSettingsReady;
      await bookNotesReady;

      timeline.instant('chapter_decode');

      if (mounted) {
        setState(() {
          _chapterStore.initialize(readerData);
          _loading = false;
        });
        _controller.chapterCount = _chapters.length;
        // 控制器跟着书走、不随阅读页销毁，上次退出时的朗读高亮还留在上面。
        _controller.setTtsHighlight(null);
        _ttsCoordinator.beginLoadBookSettings();
        _controller.setCurrentChapterIndex(readerData.initialChapterIndex);
        if (_chapters.isNotEmpty) {
          _controller.setCurrentChapterId(
              _chapters[readerData.initialChapterIndex].id);
          _ttsCoordinator.syncMediaSessionChapter();
        }
        unawaited(_refreshBookmarkState());

        if (readerData.savedProgress != null && initialLocator == null) {
          // 赶在正文第一帧之前下请求：滚动阅读器挂上时就是藏着的，定位
          // 好再露出来，不会先闪一下章首。
          _restoreChapterPosition(
            readerData.initialChapterIndex,
            readerData.savedProgress!.positionInChapter,
          );
        }
        if (readerData.savedProgress != null) {
          _controller.setTotalReadingSeconds(
              readerData.savedProgress!.totalReadingSeconds);
          final savedChapterId = readerData.savedProgress!.chapterId;
          if (initialLocator != null &&
              initialLocator.bookId == widget.bookId &&
              savedChapterId != null) {
            _navigationHistory.seedBackLocation(
              ReaderLocator(
                bookId: widget.bookId,
                chapterId: savedChapterId,
                format: readerData.book.format,
                chapterPosition: readerData.savedProgress!.positionInChapter,
              ),
            );
          }
        }
        unawaited(_preloadAdjacentChapters(readerData.initialChapterIndex));
        timeline.instant('page_render');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          timeline
            ..instant('first_readable_frame', arguments: {
              'elapsed_ms': stopwatch.elapsedMilliseconds,
            })
            ..finish(arguments: {
              'elapsed_ms': stopwatch.elapsedMilliseconds,
            });
          developer.log(
            'book_open first_readable_frame=${stopwatch.elapsedMilliseconds}ms '
            'book=${widget.bookId} format=${readerData.book.format}',
            name: 'reader.performance',
          );
          if (initialLocator != null) {
            unawaited(_applyLocator(initialLocator));
          } else {
            unawaited(_ttsCoordinator.offerResumeCheckpoint());
          }
        });
      } else {
        timeline.finish(arguments: {'cancelled': true});
      }
    } catch (e) {
      timeline.finish(arguments: {
        'error': e.runtimeType.toString(),
        'elapsed_ms': stopwatch.elapsedMilliseconds,
      });
      if (mounted) {
        setState(() {
          _error = '加载失败: $e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _preloadAdjacentChapters(int centerIndex) {
    return _chapterStore.preloadAdjacent(
      centerIndex,
      isCurrentChapter: () =>
          mounted && _controller.currentChapterIndex == centerIndex,
      onCurrentChapterLoaded: () {
        if (mounted) setState(() {});
      },
    );
  }

  void _trimChapterMemory(int centerIndex) =>
      _chapterStore.trimMemory(centerIndex);

  Future<void> _saveProgress() async {
    final chapterIndex = _controller.currentChapterIndex;
    if (_chapters.isEmpty ||
        chapterIndex < 0 ||
        chapterIndex >= _chapters.length) {
      return;
    }
    final chapter = _chapters[chapterIndex];
    final percentage = _controller.bookProgress;

    await ref.read(progressDaoProvider).saveProgress(
          bookId: widget.bookId,
          chapterId: chapter.id,
          positionInChapter: _controller.scrollPosition,
          percentage: percentage,
          totalReadingSeconds: _controller.totalReadingSeconds,
        );
  }

  /// 把章内位置（字符比例）设为 [position]，滚动模式下让正文跳过去。
  /// [focusOffset] 见 [ReaderScrollController.jumpToFraction]。
  ///
  /// 阅读器还没建出来时也可以调：控制器记下请求，列表挂上后再定位，定位
  /// 期间正文是藏着的。所以调用方不必等下一帧。
  void _restoreChapterPosition(
    int chapterIndex,
    double position, {
    int? focusOffset,
  }) {
    if (!mounted) return;
    _controller.setScrollPosition(position);
    if (_book?.format == 'pdf' || _controller.readingMode == ReadingMode.page) {
      return;
    }
    _getScrollController(chapterIndex)
        .jumpToFraction(position, focusOffset: focusOffset);
  }

  void _cancelPositionRestore() {
    for (final controller in _scrollControllers.values) {
      controller.cancelRestore();
    }
  }

  void _goToPrevious() {
    if (!mounted) return;
    if (_controller.currentChapterIndex > 0) {
      _stopTtsForManualChapterNavigation();
      _cancelPositionRestore();
      unawaited(_saveProgress());
      _chapterTransitionDirection = -1;
      _controller.setCurrentChapterIndex(_controller.currentChapterIndex - 1);
      _trimChapterMemory(_controller.currentChapterIndex);
      unawaited(_preloadAdjacentChapters(_controller.currentChapterIndex));
      _controller
          .setCurrentChapterId(_chapters[_controller.currentChapterIndex].id);
      unawaited(_refreshBookmarkState());
      if (_book?.format == 'pdf') {
        unawaited(
          _loadPdfPageContent(_controller.currentChapterIndex),
        );
        _pdfReaderKey.currentState?.goToPage(_controller.currentChapterIndex);
      }
    }
  }

  void _goToPreviousAtEnd() {
    if (!mounted) return;
    if (_controller.currentChapterIndex > 0) {
      _stopTtsForManualChapterNavigation();
      _cancelPositionRestore();
      unawaited(_saveProgress());
      _chapterTransitionDirection = -1;
      _controller
          .setCurrentChapterIndexAtEnd(_controller.currentChapterIndex - 1);
      _trimChapterMemory(_controller.currentChapterIndex);
      unawaited(_preloadAdjacentChapters(_controller.currentChapterIndex));
      _controller
          .setCurrentChapterId(_chapters[_controller.currentChapterIndex].id);
      unawaited(_refreshBookmarkState());
    }
  }

  void _goToNext() {
    if (!mounted) return;
    if (_controller.currentChapterIndex < _chapters.length - 1) {
      _stopTtsForManualChapterNavigation();
      _cancelPositionRestore();
      unawaited(_saveProgress());
      _chapterTransitionDirection = 1;
      _controller.setCurrentChapterIndex(_controller.currentChapterIndex + 1);
      _trimChapterMemory(_controller.currentChapterIndex);
      unawaited(_preloadAdjacentChapters(_controller.currentChapterIndex));
      _controller
          .setCurrentChapterId(_chapters[_controller.currentChapterIndex].id);
      unawaited(_refreshBookmarkState());
      if (_book?.format == 'pdf') {
        unawaited(
          _loadPdfPageContent(_controller.currentChapterIndex),
        );
        _pdfReaderKey.currentState?.goToPage(_controller.currentChapterIndex);
      }
    }
  }

  Future<void> _loadPdfPageContent(int chapterIndex) async {
    final loaded = await _chapterStore.loadPdfPageContent(chapterIndex);
    if (loaded && mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _volumeKeySub?.cancel();
    _volumeKeySub = null;
    if (_volumeKeyInterceptActive) {
      _volumeKeyInterceptActive = false;
      unawaited(VolumeKeyService.instance.setEnabled(false));
    }
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _autoScrollPagedTimer?.cancel();
    _autoScrollNextChapterTimer?.cancel();
    _scrollDebounce?.cancel();
    _locatorHighlightTimer?.cancel();
    _controller.pauseReadingTimer();
    WakelockPlus.disable();
    _todaySecondsFlush?.cancel();
    _todaySecondsFlush = null;
    _flushReadingSeconds();
    unawaited(_controller.flushProgress(_progressDao));
    for (final sc in _scrollControllers.values) {
      sc.dispose();
    }
    _ttsCoordinator.dispose();
    _activeBookTracker.leave(widget.bookId);
    // 退出阅读器就交还给全局的方向设置。dispose 里不能再碰 ref，所以用
    // 上次 apply 时记下的值。
    if (supportsReaderLandscape) applyAppOrientation(_appOrientation);
    super.dispose();
  }

  /// 「阅读时横屏」开着就锁横屏，关了就回到全局的方向设置。快捷设置里
  /// 的开关会在阅读中途切换，所以 build 里还 listen 着它。
  void _applyReaderOrientation(ReadingPreferences prefs) {
    if (!supportsReaderLandscape) return;
    _appOrientation = prefs.preferredOrientation;
    if (prefs.readerLandscape) {
      applyReaderLandscape();
    } else {
      applyAppOrientation(prefs.preferredOrientation);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _appInForeground = false;
      _syncVolumeKeyInterception();
      if (_autoScrollActive && !_autoScrollPaused) {
        _setAutoScrollPaused(true);
      }
      _controller.pauseReadingTimer();
      // 退到后台后进程随时可能被系统回收，缓冲里的秒数必须立刻落盘。
      _todaySecondsFlush?.cancel();
      _todaySecondsFlush = null;
      _flushReadingSeconds();
      _ttsCoordinator.onAppBackgrounded();
      unawaited(_saveProgress());
    } else if (state == AppLifecycleState.resumed) {
      _appInForeground = true;
      _syncVolumeKeyInterception();
      _controller.startReadingTimer();
    }
  }

  void _syncVolumeKeyInterception() {
    if (!mounted) return;
    final prefs = ref.read(preferencesProvider);
    final tts = ref.read(ttsServiceProvider);
    final shouldIntercept = _appInForeground &&
        prefs.volumeKeyTurnPage &&
        !tts.isPlaying &&
        !tts.isPaused;
    if (shouldIntercept == _volumeKeyInterceptActive) return;
    _volumeKeyInterceptActive = shouldIntercept;
    unawaited(VolumeKeyService.instance.setEnabled(shouldIntercept));
  }

  void _handleVolumeKey(VolumeKeyDirection direction) {
    if (!mounted || _loading || _chapters.isEmpty) return;
    final step = direction == VolumeKeyDirection.down ? 1 : -1;
    if (_book?.format == 'pdf') {
      final target =
          (_controller.currentChapterIndex + step).clamp(0, _chapters.length - 1);
      if (target != _controller.currentChapterIndex) {
        _pdfReaderKey.currentState?.goToPage(target);
      }
      return;
    }
    if (_controller.readingMode == ReadingMode.page) {
      _handleTapTurnPage(step);
      return;
    }
    final sc = _scrollControllers[_controller.currentChapterIndex];
    if (sc == null || !sc.hasClients) return;
    final pos = sc.position;
    final delta = pos.viewportDimension * 0.85;
    if (step > 0) {
      if (pos.pixels >= pos.maxScrollExtent - 2) {
        if (_controller.currentChapterIndex < _chapters.length - 1) {
          _goToNext();
        }
        return;
      }
      final target =
          (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      unawaited(
        sc.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      if (pos.pixels <= pos.minScrollExtent + 2) {
        if (_controller.currentChapterIndex > 0) {
          _goToPreviousAtEnd();
        }
        return;
      }
      final target =
          (pos.pixels - delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      unawaited(
        sc.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _toggleAutoScroll() {
    if (_autoScrollActive) {
      _stopAutoScroll();
    } else {
      _startAutoScroll();
    }
  }

  void _startAutoScroll() {
    if (_book?.format == 'pdf' || _chapters.isEmpty) return;
    _controller.setToolbarVisible(false);
    setState(() {
      _autoScrollActive = true;
      _autoScrollPaused = false;
    });
    WakelockPlus.enable();
    _startAutoScrollEngine();
  }

  void _stopAutoScroll() {
    _stopAutoScrollEngine();
    if (_autoScrollActive && mounted) {
      setState(() {
        _autoScrollActive = false;
        _autoScrollPaused = false;
      });
    } else {
      _autoScrollActive = false;
      _autoScrollPaused = false;
    }
    if (mounted && !ref.read(preferencesProvider).keepScreenOn) {
      WakelockPlus.disable();
    }
  }

  void _setAutoScrollPaused(bool paused) {
    if (!_autoScrollActive || _autoScrollPaused == paused) return;
    setState(() => _autoScrollPaused = paused);
    if (paused) {
      _stopAutoScrollEngine();
    } else {
      _startAutoScrollEngine();
    }
  }

  void _startAutoScrollEngine() {
    _stopAutoScrollEngine();
    if (!_autoScrollActive || _autoScrollPaused) return;
    if (_controller.readingMode == ReadingMode.page) {
      _restartAutoScrollPagedTimer();
      return;
    }
    _lastAutoScrollElapsed = null;
    _autoScrollTicker ??= createTicker(_onAutoScrollTick);
    if (!_autoScrollTicker!.isActive) {
      _autoScrollTicker!.start();
    }
  }

  void _stopAutoScrollEngine() {
    _autoScrollTicker?.stop();
    _lastAutoScrollElapsed = null;
    _autoScrollPagedTimer?.cancel();
    _autoScrollPagedTimer = null;
    _autoScrollNextChapterTimer?.cancel();
    _autoScrollNextChapterTimer = null;
  }

  void _restartAutoScrollPagedTimer() {
    _autoScrollPagedTimer?.cancel();
    if (!_autoScrollActive ||
        _autoScrollPaused ||
        _controller.readingMode != ReadingMode.page) {
      return;
    }
    final speed = ref.read(preferencesProvider).autoScrollSpeed;
    final seconds = ReaderAutoScrollBar.pagedIntervalSeconds(speed);
    _autoScrollPagedTimer = Timer.periodic(Duration(seconds: seconds), (_) {
      if (!mounted || !_autoScrollActive || _autoScrollPaused) return;
      if (_controller.toolbarVisible) {
        _setAutoScrollPaused(true);
        return;
      }
      final atLastChapter =
          _controller.currentChapterIndex >= _chapters.length - 1;
      final atLastPage = _totalPagedPages > 0 &&
          _currentPagedPage >= _totalPagedPages - 1;
      if (atLastChapter && atLastPage) {
        _stopAutoScroll();
        return;
      }
      _pagedReaderController.turnNextPage();
    });
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!mounted || !_autoScrollActive || _autoScrollPaused) return;
    if (_controller.toolbarVisible) {
      _setAutoScrollPaused(true);
      return;
    }
    final prev = _lastAutoScrollElapsed;
    _lastAutoScrollElapsed = elapsed;
    if (prev == null) return;
    final dt = (elapsed - prev).inMicroseconds / 1e6;
    if (dt <= 0 || dt > 0.25) return;

    final sc = _scrollControllers[_controller.currentChapterIndex];
    if (sc == null || !sc.hasClients) return;
    final pos = sc.position;
    if (pos.maxScrollExtent <= 0 || pos.pixels >= pos.maxScrollExtent - 0.5) {
      if (_controller.currentChapterIndex < _chapters.length - 1) {
        _autoScrollNextChapterTimer ??= Timer(
          const Duration(milliseconds: 1200),
          () {
            _autoScrollNextChapterTimer = null;
            if (!mounted || !_autoScrollActive || _autoScrollPaused) return;
            _goToNext();
          },
        );
      } else {
        _stopAutoScroll();
      }
      return;
    }
    final speed = ref.read(preferencesProvider).autoScrollSpeed;
    final next = (pos.pixels + speed * dt)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent);
    sc.jumpTo(next);
  }

  ({String displayContent, String readableText}) _cleanedChapterAt(
    int chapterIndex,
    String rawContent,
    List<TextCleanupRule> rules,
  ) {
    final isEpub = _book?.format == 'epub';
    if (rules.isEmpty || rawContent.isEmpty) {
      return (
        displayContent: rawContent,
        readableText: _chapterStore.readableTextAt(chapterIndex),
      );
    }
    final cached = _cleanedChapterCache;
    if (cached != null &&
        cached.chapterIndex == chapterIndex &&
        identical(cached.raw, rawContent) &&
        _rulesEqual(cached.rules, rules)) {
      return (
        displayContent: cached.displayContent,
        readableText: cached.readableText,
      );
    }
    final displayContent = isEpub
        ? TextCleanupService.applyToHtml(rawContent, rules)
        : TextCleanupService.apply(rawContent, rules);
    final readableText = isEpub
        ? EpubParser.stripHtml(displayContent)
        : displayContent;
    _cleanedChapterCache = (
      chapterIndex: chapterIndex,
      raw: rawContent,
      rules: List<TextCleanupRule>.unmodifiable(rules),
      displayContent: displayContent,
      readableText: readableText,
    );
    return (displayContent: displayContent, readableText: readableText);
  }

  String _readableTextForTts(int chapterIndex) {
    final raw = _chapterStore.rawContentAt(chapterIndex);
    final rules = ref.read(effectiveTextCleanupRulesProvider(widget.bookId));
    return _cleanedChapterAt(chapterIndex, raw, rules).readableText;
  }

  bool _rulesEqual(List<TextCleanupRule> a, List<TextCleanupRule> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  String? _computeFooterRemainingLabel(
    int chapterIndex,
    String readableText,
    ReadingMode mode,
  ) {
    if (_book?.format == 'pdf') {
      final remaining = (_chapters.length - 1 - chapterIndex).clamp(0, 999999);
      return remaining == 0 ? '末页' : '余 $remaining 页';
    }
    if (mode == ReadingMode.page &&
        _pagedChapterIndex == chapterIndex &&
        _totalPagedPages > 0) {
      final remaining =
          (_totalPagedPages - 1 - _currentPagedPage).clamp(0, _totalPagedPages);
      if (remaining == 0) return '本章末页';
      return '本章余 $remaining 页';
    }
    if (readableText.isEmpty) return null;
    final remainingChars =
        (readableText.length * (1.0 - _controller.scrollPosition.clamp(0.0, 1.0)))
            .round();
    if (remainingChars <= 80) return '将近章尾';
    final minutes = (remainingChars / 450).ceil().clamp(1, 999);
    return '本章约 $minutes 分钟';
  }

  void _openTextCleanupSheet() {
    final chapterIndex = _controller.currentChapterIndex;
    final sample = _chapterStore.readableTextAt(chapterIndex);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TextCleanupSheet(
        bookId: widget.bookId,
        bookTitle: _book?.title ?? '当前书籍',
        sampleText: sample,
      ),
    );
  }

  /// 把缓冲的阅读秒数落盘到 `reading_sessions`。
  ///
  /// 跨零点时最多有 30 秒被算进后一天，可以接受。
  void _flushReadingSeconds() {
    final pending = _todaySecondsBuffer;
    if (pending <= 0) return;
    _todaySecondsBuffer = 0;
    unawaited(_progressDao.addSessionSeconds(
      bookId: widget.bookId,
      date: localDateString(),
      seconds: pending,
    ));
  }

  void _onScrollUpdate(double position) {
    _controller.setScrollPosition(position);
    _scheduleProgressSave(const Duration(milliseconds: 750));
  }

  void _onPagePositionChanged(double position) {
    _controller.setScrollPosition(position);
    _scheduleProgressSave(const Duration(milliseconds: 200));
  }

  void _scheduleProgressSave(Duration delay) {
    _scrollDebounce?.cancel();
    _scrollDebounce = Timer(
      delay,
      () {
        _scrollDebounce = null;
        unawaited(_saveProgress());
      },
    );
  }

  Future<void> _applyLocator(
    ReaderLocator locator, {
    bool recordHistory = false,
  }) async {
    if (locator.bookId != widget.bookId || _chapters.isEmpty) return;

    var chapterIndex = locator.chapterId == null
        ? _controller.currentChapterIndex
        : _chapters.indexWhere((chapter) => chapter.id == locator.chapterId);
    if (_book?.format == 'pdf' && locator.pageNumber != null) {
      chapterIndex = locator.pageNumber!.clamp(0, _chapters.length - 1).toInt();
    }
    if (chapterIndex < 0 || chapterIndex >= _chapters.length) return;

    if (_book?.format == 'pdf') {
      if (recordHistory) {
        _recordNavigationJump(
          ReaderLocator(
            bookId: widget.bookId,
            chapterId: _chapters[chapterIndex].id,
            format: 'pdf',
            pageNumber: chapterIndex,
            chapterPosition: locator.chapterPosition,
          ),
        );
      }
      _clearLocatorHighlight();
      _goToChapter(chapterIndex, position: locator.chapterPosition);
      return;
    }

    await _chapterStore.ensureChapterLoaded(chapterIndex);
    if (!mounted) return;

    final resolution = locator.resolveIn(
      _chapterStore.readableTextAt(chapterIndex),
    );
    final targetPosition =
        resolution?.position ?? locator.chapterPosition ?? 0.0;
    if (recordHistory) {
      _recordNavigationJump(
        ReaderLocator(
          bookId: widget.bookId,
          chapterId: _chapters[chapterIndex].id,
          format: _book?.format,
          textOffsetStart: resolution?.textOffsetStart,
          textOffsetEnd: resolution?.textOffsetEnd,
          chapterPosition: targetPosition,
          query: locator.query,
          selectedText: locator.selectedText,
          contextBefore: locator.contextBefore,
          contextAfter: locator.contextAfter,
          contextHash: locator.contextHash,
        ),
      );
    }
    // 找到了具体文字（搜索结果、AI 引用、笔记）就让那句露在正文区上部；
    // 只有位置的（返回上一个阅读位置）照原样停在顶部那一行。
    _goToChapter(
      chapterIndex,
      position: targetPosition,
      focusOffset: resolution?.textOffsetStart,
    );
    if (!mounted) return;

    _locatorHighlightTimer?.cancel();
    setState(() {
      _locatorHighlightStart = resolution?.textOffsetStart;
      _locatorHighlightEnd = resolution?.textOffsetEnd;
    });
    if (_locatorHighlightStart != null && _locatorHighlightEnd != null) {
      _locatorHighlightTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) _clearLocatorHighlight();
      });
    }
    _scheduleProgressSave(const Duration(milliseconds: 200));
  }

  Future<void> _handleEpubLink(HtmlTextLink link) async {
    if (_book?.format != 'epub' || _chapters.isEmpty) return;
    final sourceIndex = _controller.currentChapterIndex;
    EpubLinkTarget? target;
    final href = link.href.trim();

    try {
      final uri = Uri.parse(href);
      if (uri.hasScheme || href.startsWith('//')) {
        _showReaderMessage('离线阅读模式暂不打开外部链接。');
        return;
      }
      if (uri.path.isEmpty) {
        target = EpubLinkTarget(
          chapterIndex: sourceIndex,
          anchor:
              uri.fragment.isEmpty ? null : Uri.decodeComponent(uri.fragment),
        );
      } else {
        final chapterFileNames = await _chapterStore.loadEpubChapterFileNames();
        if (!mounted) return;
        target = EpubParser.resolveChapterHref(
          chapterFileNames,
          sourceIndex,
          href,
        );
      }
    } on FormatException {
      target = null;
    } catch (error, stackTrace) {
      developer.log(
        'Failed to resolve EPUB link',
        name: 'reader.epub_link',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) _showReaderMessage('无法读取这个 EPUB 链接。');
      return;
    }

    if (target == null ||
        target.chapterIndex < 0 ||
        target.chapterIndex >= _chapters.length) {
      _showReaderMessage('无法定位这个 EPUB 链接。');
      return;
    }

    final targetHtml =
        await _chapterStore.ensureChapterLoaded(target.chapterIndex);
    if (!mounted) return;
    final anchorTarget = target.anchor == null
        ? null
        : extractHtmlAnchorTarget(targetHtml, target.anchor!);
    if (target.anchor != null && anchorTarget == null) {
      _showReaderMessage('链接指向的正文位置不存在。');
      return;
    }

    if (link.isFootnote) {
      if (anchorTarget == null) {
        _showReaderMessage('无法解析这条脚注。');
        return;
      }
      final openInText = await ReaderOverlays.showEpubFootnote(
        context,
        text: anchorTarget.text,
        label: link.label.isEmpty ? null : '脚注 ${link.label}',
      );
      if (!mounted || !openInText) return;
    }

    final readableText = EpubParser.stripHtml(targetHtml);
    final start = anchorTarget?.offset.clamp(0, readableText.length).toInt();
    final end = start == null
        ? null
        : (start + anchorTarget!.text.length)
            .clamp(start, readableText.length)
            .toInt();
    final anchorJson = start == null || end == null
        ? const <String, dynamic>{}
        : ReaderLocator.textAnchorJson(readableText, start, end);

    await _applyLocator(
      ReaderLocator(
        bookId: widget.bookId,
        chapterId: _chapters[target.chapterIndex].id,
        format: 'epub',
        textOffsetStart: start,
        textOffsetEnd: end,
        chapterPosition: start == null ? 0 : null,
        query: anchorTarget?.text,
        selectedText: anchorJson['selectedText'] as String?,
        contextBefore: anchorJson['contextBefore'] as String?,
        contextAfter: anchorJson['contextAfter'] as String?,
        contextHash: anchorJson['contextHash'] as String?,
      ),
      recordHistory: true,
    );
  }

  Future<void> _previewEpubImage(int chapterIndex, String imageSrc) async {
    final bytes = await _chapterStore.loadEpubImage(chapterIndex, imageSrc);
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      _showReaderMessage('无法加载这张插图。');
      return;
    }
    await ReaderOverlays.showImagePreview(context, bytes: bytes);
  }

  void _markInlineTapHandled() {
    _suppressTapTurnOnce = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _suppressTapTurnOnce = false;
    });
  }

  void _handleTapTurnPage(int step) {
    if (_suppressTapTurnOnce) {
      _suppressTapTurnOnce = false;
      return;
    }
    if (step < 0) {
      _pagedReaderController.turnPreviousPage();
    } else {
      _pagedReaderController.turnNextPage();
    }
  }

  void _showReaderMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _clearLocatorHighlight() {
    _locatorHighlightTimer?.cancel();
    _locatorHighlightTimer = null;
    if (_locatorHighlightStart == null && _locatorHighlightEnd == null) return;
    if (mounted) {
      setState(() {
        _locatorHighlightStart = null;
        _locatorHighlightEnd = null;
      });
    } else {
      _locatorHighlightStart = null;
      _locatorHighlightEnd = null;
    }
  }

  ReaderLocator _currentNavigationLocation() {
    final chapterIndex =
        _controller.currentChapterIndex.clamp(0, _chapters.length - 1);
    return ReaderLocator(
      bookId: widget.bookId,
      chapterId: _chapters[chapterIndex].id,
      format: _book?.format,
      pageNumber: _book?.format == 'pdf' ? chapterIndex : null,
      chapterPosition: _controller.scrollPosition,
    );
  }

  void _recordNavigationJump(ReaderLocator target) {
    final changed = _navigationHistory.recordJump(
      current: _currentNavigationLocation(),
      target: target,
    );
    if (changed && mounted) setState(() {});
  }

  void _goBackInHistory() {
    final target = _navigationHistory.goBack(_currentNavigationLocation());
    if (target == null) return;
    setState(() {});
    unawaited(_applyLocator(target));
  }

  void _goForwardInHistory() {
    final target = _navigationHistory.goForward(_currentNavigationLocation());
    if (target == null) return;
    setState(() {});
    unawaited(_applyLocator(target));
  }

  Future<void> _exitReader() async {
    if (_exitInProgress) return;
    _exitInProgress = true;
    _scrollDebounce?.cancel();
    try {
      await _saveProgress();
      await _ttsCoordinator.clearCheckpointOnExit();
    } catch (error, stackTrace) {
      developer.log(
        'Failed to save reading progress before exit',
        name: 'reader.progress',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _triggerSilentReadingStateSync();
    if (!mounted) return;
    setState(() => _allowPop = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  void _triggerSilentReadingStateSync() {
    if (!mounted) return;
    try {
      final config = ref.read(webDavConfigProvider);
      final autoSync = ref.read(autoReadingStateSyncServiceProvider);
      if (!autoSync.enabled || !config.isComplete) return;
      final container = ProviderScope.containerOf(context, listen: false);
      final bookId = widget.bookId;
      unawaited(
        autoSync.syncIfEnabled(config).then((result) {
          if (result == null || !result.hasLocalChanges) return;
          try {
            container.invalidate(allNotesProvider);
            container.invalidate(notesForBookProvider(bookId));
            container.invalidate(allReadingProgressProvider);
            container.invalidate(readingStatsProvider);
            container.invalidate(readingHeatmapProvider);
          } catch (_) {
            // 容器在测试销毁等场景已关闭时静默跳过。
          }
        }),
      );
    } catch (_) {
      // 未配置偏好或测试环境未注入 WebDAV Provider 时静默跳过。
    }
  }

  void _showTtsPanel(String content) {
    ReaderOverlays.showTtsPanel(
      context,
      content,
      chapterListenable: _controller,
      currentChapterIndex: () => _controller.currentChapterIndex,
      chapterCount: _chapters.length,
      onPreviousChapter: _ttsCoordinator.playPreviousChapter,
      onNextChapter: _ttsCoordinator.playNextChapter,
      onBeforePlay: _ttsCoordinator.prepareForPlayback,
      onStartPlayback: _ttsCoordinator.startFromReadingPosition,
      onSpeechRateChanged: _ttsCoordinator.updateSpeechRate,
      onLanguageChanged: _ttsCoordinator.updateLanguage,
      onVoiceChanged: _ttsCoordinator.updateVoice,
      onSleepTimerChanged: _ttsCoordinator.updateSleepTimer,
      onResetBookSettings: _ttsCoordinator.resetBookSettings,
    );
  }

  Future<bool> _confirmResumeTtsCheckpoint(
    String chapterTitle,
    int percent,
  ) async {
    final shouldResume = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('继续上次朗读？'),
        content: Text('上次朗读停在「$chapterTitle」约 $percent% 处。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('不继续'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('继续朗读'),
          ),
        ],
      ),
    );
    return shouldResume == true;
  }

  void _switchChapterForTts(int targetIndex) {
    _cancelPositionRestore();
    _chapterTransitionDirection =
        targetIndex >= _controller.currentChapterIndex ? 1 : -1;
    _controller.setCurrentChapterIndex(targetIndex);
    _controller.setCurrentChapterId(_chapters[targetIndex].id);
    _trimChapterMemory(targetIndex);
    unawaited(_preloadAdjacentChapters(targetIndex));
    unawaited(_refreshBookmarkState());
  }

  void _showTtsMessage(String message, {Duration? duration}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: duration ?? const Duration(seconds: 4),
      ),
    );
  }

  void _stopTtsForManualChapterNavigation() =>
      _ttsCoordinator.stopForManualNavigation();

  Future<void> _openReadPassage(
    String selectedText,
    int startOffset,
    int endOffset,
  ) async {
    final term = selectedText.trim();
    if (term.isEmpty) return;
    if (term.length > 120) {
      _showReaderMessage('查前文最多支持 120 个字符，请缩短选区。');
      return;
    }

    final index = _controller.currentChapterIndex;
    if (index < 0 ||
        index >= _chapters.length ||
        index >= _chapterContents.length) {
      return;
    }
    final text = _chapterStore.readableTextAt(index);
    // 不用章内百分比猜边界，也不在后文里猜同名词的出现位置。
    if (startOffset < 0 ||
        endOffset <= startOffset ||
        endOffset > text.length ||
        text.substring(startOffset, endOffset) != selectedText) {
      _showReaderMessage('无法确认选区在正文中的位置，请重新选择。');
      return;
    }
    final cutoff =
        endOffset - (selectedText.length - selectedText.trimRight().length);
    final results = _chapterStore.searchReadPassages(
      term: term,
      targetChapters: _chapters.sublist(0, index + 1),
      selectedChapterText: text,
      readEnd: cutoff,
    );
    final locator = await showModalBottomSheet<ReaderLocator>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ReadPassageSheet(query: term, results: results),
    );
    if (!mounted || locator == null) return;
    await _applyLocator(locator, recordHistory: true);
  }

  Future<void> _openAiSourceReference(AiSourceReference reference) async {
    if (reference.bookId != null && reference.bookId != widget.bookId) return;
    final locator = reference.locator ??
        ReaderLocator(
          bookId: reference.bookId ?? widget.bookId,
          chapterId: reference.chapterId,
          chapterPosition: reference.chapterPosition,
          query: reference.query,
        );
    if (locator.bookId != widget.bookId) return;
    if (_chapters.any((chapter) => chapter.id == locator.chapterId) ||
        (_book?.format == 'pdf' &&
            locator.pageNumber != null &&
            locator.pageNumber! >= 0 &&
            locator.pageNumber! < _chapters.length)) {
      await _applyLocator(locator, recordHistory: true);
      return;
    }

    final noteId = reference.noteId;
    if (reference.type == 'note' && noteId != null) {
      try {
        final note = await ref.read(noteDaoProvider).getNoteById(noteId);
        if (!mounted) return;
        if (note != null &&
            note.bookId == widget.bookId &&
            _chapters.any((chapter) => chapter.id == note.chapterId)) {
          final bookmark = note.type == 'bookmark';
          final position = note.positionStart;
          await _applyLocator(
            ReaderLocator(
              bookId: widget.bookId,
              chapterId: note.chapterId,
              pageNumber: note.pageNumber,
              textOffsetStart: bookmark ? null : position,
              textOffsetEnd: bookmark ? null : note.positionEnd,
              selectedText: bookmark ? null : note.selectedText,
              chapterPosition: bookmark && position != null
                  ? (position / 10000).clamp(0.0, 1.0)
                  : null,
            ),
            recordHistory: true,
          );
          return;
        }
      } catch (error, stackTrace) {
        developer.log('Unable to recover a previous note source',
            error: error, stackTrace: stackTrace);
      }
    }

    final anchor = locator.selectedText?.trim();
    final excerpt = reference.snippet.trim();
    final excerptAnchor = excerpt.replaceAll(RegExp(r'^[…]+|[…]+$'), '').trim();
    final hasContext = (locator.contextBefore?.trim().length ?? 0) >= 4 ||
        (locator.contextAfter?.trim().length ?? 0) >= 4;
    final exact = anchor != null && (anchor.length >= 12 || hasContext)
        ? anchor
        : excerptAnchor.length >= 8
            ? excerptAnchor
            : '';
    final usesAnchor = exact == anchor;
    final search = StalePassageSearch(
      bookId: widget.bookId,
      exactAnchor: exact,
      contextBefore: usesAnchor ? locator.contextBefore : null,
      contextAfter: usesAnchor ? locator.contextAfter : null,
      contextHash: usesAnchor ? locator.contextHash : null,
    );
    if (reference.type == 'chapter' &&
        exact.isNotEmpty &&
        _book?.format != 'pdf') {
      var completed = false;
      try {
        await for (final chapter
            in _chapterStore.passageChapters(List.of(_chapters))) {
          if (!mounted) return;
          search.add(chapter);
        }
        completed = true;
      } catch (error, stackTrace) {
        developer.log('Unable to recover a previous AI source',
            error: error, stackTrace: stackTrace);
      }
      if (!mounted) return;
      final target = completed ? search.result : null;
      if (target != null) {
        await _applyLocator(target, recordHistory: true);
        return;
      }
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(search.ambiguous ? '原文有多处相同内容' : '旧引用无法定位'),
        content: SingleChildScrollView(
          child: SelectableText(
            excerpt.isEmpty ? '这条引用没有保存可供查找的原文。' : excerpt,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showAiPanel(
    String? initialPrompt, [
    String? selectedText,
  ]) {
    final content = _controller.currentChapterIndex < _chapterContents.length
        ? _chapterStore.readableTextAt(_controller.currentChapterIndex)
        : null;
    final chapter = _chapters.isNotEmpty
        ? _chapters[_controller.currentChapterIndex]
        : null;

    ReaderOverlays.showAiPanel(
      context,
      bookId: widget.bookId,
      book: _book,
      chapter: chapter,
      controller: _controller,
      chapterContent: content,
      initialPrompt: initialPrompt,
      selectedText: selectedText,
      spoilerProtectionLevel:
          ref.read(spoilerProtectionProvider).levelFor(widget.bookId),
      onOpenReference: _openAiSourceReference,
    );
  }

  Future<void> _refreshBookmarkState() async {
    if (_chapters.isEmpty) return;
    final chapterId = _chapters[_controller.currentChapterIndex].id;
    final bm = await ref.read(noteDaoProvider).bookmarkFor(
          widget.bookId,
          chapterId,
        );
    if (mounted) setState(() => _isBookmarked = bm != null);
  }

  Future<void> _toggleBookmark() async {
    final chapterId = _chapters[_controller.currentChapterIndex].id;
    final dao = ref.read(noteDaoProvider);
    final existing = await dao.bookmarkFor(widget.bookId, chapterId);
    if (existing != null) {
      await ref.read(noteServiceProvider).deleteNote(existing.id);
      if (mounted) setState(() => _isBookmarked = false);
    } else {
      await ref.read(noteServiceProvider).addBookmark(
            bookId: widget.bookId,
            chapterId: chapterId,
            position: _controller.scrollPosition,
          );
      if (mounted) setState(() => _isBookmarked = true);
    }
  }

  void _goToChapter(int index, {double? position, int? focusOffset}) {
    if (index < 0 || index >= _chapters.length) return;
    _stopTtsForManualChapterNavigation();
    final targetPosition = position?.clamp(0.0, 1.0).toDouble();
    _cancelPositionRestore();
    unawaited(_saveProgress());
    final changedChapter = index != _controller.currentChapterIndex;
    if (changedChapter) {
      _chapterTransitionDirection =
          index > _controller.currentChapterIndex ? 1 : -1;
      _controller.setCurrentChapterIndex(index);
    }
    _trimChapterMemory(index);
    unawaited(_preloadAdjacentChapters(index));
    _controller.setCurrentChapterId(_chapters[index].id);
    if (targetPosition != null) {
      _controller.setScrollPosition(targetPosition);
    }
    unawaited(_refreshBookmarkState());
    if (_book?.format == 'pdf') {
      unawaited(_loadPdfPageContent(index));
      _pdfReaderKey.currentState?.goToPage(_controller.currentChapterIndex);
    } else if (targetPosition != null) {
      if (_controller.readingMode == ReadingMode.scroll) {
        _restoreChapterPosition(
          index,
          targetPosition,
          focusOffset: focusOffset,
        );
      } else {
        _scheduleProgressSave(const Duration(milliseconds: 200));
      }
    } else if (changedChapter &&
        _controller.readingMode == ReadingMode.scroll) {
      _restoreChapterPosition(index, 0);
    }
  }

  void _goToChapterFromNavigation(int index, {double? position}) {
    if (index < 0 || index >= _chapters.length) return;
    final targetPosition = position?.clamp(0.0, 1.0).toDouble() ?? 0.0;
    _recordNavigationJump(
      ReaderLocator(
        bookId: widget.bookId,
        chapterId: _chapters[index].id,
        format: _book?.format,
        pageNumber: _book?.format == 'pdf' ? index : null,
        chapterPosition: targetPosition,
      ),
    );
    _goToChapter(index, position: targetPosition);
  }

  bool _hasBoundBookSource() {
    try {
      return ref
              .read(bookSourceStoreProvider)
              .findConfigForBookId(widget.bookId) !=
          null;
    } on UnimplementedError {
      return false;
    }
  }

  Future<List<Chapter>?> _syncCurrentBookFromSource() async {
    if (_syncingRemoteBook || !mounted) return null;
    final previousCount = _chapters.length;
    final currentIndex = _controller.currentChapterIndex;
    final currentPosition = _controller.scrollPosition;
    setState(() => _syncingRemoteBook = true);
    try {
      await _saveProgress();
      final outcome = await ref
          .read(bookSourceSyncServiceProvider)
          .syncLocalBookById(
            widget.bookId,
            clearBadgeOnSync: true,
            allowActiveBook: true,
          );
      if (!mounted) return null;
      if (outcome == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('本书未绑定可用的在线书源')),
        );
        return null;
      }
      if (!outcome.updated) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已是最新章节，暂无更新')),
        );
        return _chapters;
      }

      final readerData = await ref
          .read(readerDataLoaderProvider)
          .loadBook(widget.bookId);
      if (!mounted || readerData == null) return null;

      final nextIndex = readerData.chapters.isEmpty
          ? 0
          : readerData.initialChapterIndex
              .clamp(0, readerData.chapters.length - 1)
              .toInt();
      final nextPosition = (readerData.savedProgress?.positionInChapter ??
              currentPosition)
          .clamp(0.0, 1.0)
          .toDouble();

      _stopTtsForManualChapterNavigation();
      _cancelPositionRestore();
      setState(() {
        _chapterStore.initialize(readerData);
        _cleanedChapterCache = null;
        _pagedChapterIndex = -1;
        _currentPagedPage = 0;
        _totalPagedPages = 0;
      });
      _controller.chapterCount = _chapters.length;
      if (_chapters.isNotEmpty) {
        _controller.setCurrentChapterIndex(nextIndex);
        _controller.setCurrentChapterId(_chapters[nextIndex].id);
        _controller.setScrollPosition(nextPosition);
        _trimChapterMemory(nextIndex);
        unawaited(_preloadAdjacentChapters(nextIndex));
        unawaited(_refreshBookmarkState());
        _ttsCoordinator.syncMediaSessionChapter();
        if (_book?.format == 'pdf') {
          unawaited(_loadPdfPageContent(nextIndex));
          _pdfReaderKey.currentState?.goToPage(nextIndex);
        } else {
          _restoreChapterPosition(nextIndex, nextPosition);
        }
      }
      if (!mounted) return null;
      ref.invalidate(booksProvider);
      ref.invalidate(shelfBooksProvider);
      ref.invalidate(allReadingProgressProvider);
      _invalidateNoteProviders();

      final hasNewNext = nextIndex < _chapters.length - 1 &&
          currentIndex >= previousCount - 1 &&
          _chapters.length > previousCount;
      final summary = '已更新'
          '${outcome.addedChapters > 0 ? '，新增 ${outcome.addedChapters} 章' : ''}'
          '${outcome.modifiedChapters > 0 ? '，修订 ${outcome.modifiedChapters} 章' : ''}';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(summary),
            action: hasNewNext
                ? SnackBarAction(
                    label: '读下一章',
                    onPressed: () {
                      if (mounted) _goToNext();
                    },
                  )
                : null,
          ),
        );
      return _chapters;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('检查新章失败：$error')),
        );
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _syncingRemoteBook = false);
      }
    }
  }

  void _promptSyncAtLastChapter() {
    if (!mounted || _syncingRemoteBook) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已读到当前最后一章'),
          action: SnackBarAction(
            label: '检查新章',
            onPressed: () => unawaited(_syncCurrentBookFromSource()),
          ),
        ),
      );
  }

  void _showToc() {
    final noteDao = ref.read(noteDaoProvider);
    final noteService = ref.read(noteServiceProvider);
    ReaderTocSheet.show(
      context,
      chapters: _chapters,
      controller: _controller,
      noteDao: noteDao,
      onChapterSelected: _goToChapterFromNavigation,
      onBookmarkSelected: (idx, pos) =>
          _goToChapterFromNavigation(idx, position: pos),
      onBookmarkDeleted: (noteId) async {
        await noteService.deleteNote(noteId);
        if (!mounted) return;
        _invalidateNoteProviders();
        await _refreshBookmarkState();
      },
      loadNotes: () async {
        final notes = await noteDao.getNotesForBook(widget.bookId);
        return notes.where((note) => note.type != 'bookmark').toList();
      },
      onNoteSelected: (note) {
        if (note.chapterId == null && note.pageNumber == null) {
          unawaited(
            Navigator.of(context, rootNavigator: true)
                .push<void>(
              GlassPageRoute(builder: (_) => NoteEditor(noteId: note.id)),
            )
                .then((_) {
              if (mounted) _invalidateNoteProviders();
            }),
          );
          return;
        }
        final locator = ReaderLocator(
          bookId: widget.bookId,
          chapterId: note.chapterId,
          format: _book?.format,
          pageNumber: note.pageNumber,
          textOffsetStart: note.positionStart,
          textOffsetEnd: note.positionEnd,
          selectedText: note.selectedText,
        );
        _controller.setToolbarVisible(false);
        unawaited(_applyLocator(locator, recordHistory: true));
      },
      onNoteDeleted: (note) async {
        await noteService.deleteNote(note.id);
        if (!mounted) return;
        _invalidateNoteProviders();
      },
      onSyncRemoteBook:
          _hasBoundBookSource() ? _syncCurrentBookFromSource : null,
      onSyncNotesToSource: _book == null
          ? null
          : () => unawaited(_syncBookNotesToSource()),
    );
  }

  Future<void> _syncBookNotesToSource() async {
    final book = _book;
    if (book == null || !mounted) return;
    final notes = await ref.read(noteDaoProvider).getNotesForBook(book.id);
    if (!mounted) return;
    await showNoteWritebackDialog(context, ref, book: book, notes: notes);
  }

  Future<void> _showInBookSearch() async {
    final book = _book;
    if (book == null || _chapters.isEmpty) return;
    final spoilerLevel =
        ref.read(spoilerProtectionProvider).levelFor(widget.bookId);
    final locator = await ReaderSearchSheet.show(
      context,
      bookId: widget.bookId,
      bookFormat: book.format,
      chapters: _chapters,
      currentChapterIndex: _controller.currentChapterIndex,
      initialReadOnly: spoilerLevel != SpoilerProtectionLevel.fullBook,
      onSearch: (query, {maxSortOrder}) =>
          ref.read(searchServiceProvider).searchInBook(
                widget.bookId,
                query,
                maxSortOrder: maxSortOrder,
              ),
    );
    if (!mounted || locator == null) return;
    _controller.setToolbarVisible(false);
    await _applyLocator(locator, recordHistory: true);
  }

  void _invalidateNoteProviders() {
    ref.invalidate(notesForBookProvider(widget.bookId));
    ref.invalidate(allNotesProvider);
  }

  Future<void> _handleHighlight(String text, int start, int end) async {
    if (!mounted || _chapters.isEmpty) return;
    await ReaderOverlays.handleHighlight(
      context,
      bookId: widget.bookId,
      chapter: _chapters[_controller.currentChapterIndex],
      text: text,
      start: start,
      end: end,
      noteService: ref.read(noteServiceProvider),
    );
    if (mounted) _invalidateNoteProviders();
  }

  Future<void> _handleNote(String text, int start, int end) async {
    if (!mounted || _chapters.isEmpty) return;
    await ReaderOverlays.handleNote(
      context,
      bookId: widget.bookId,
      chapter: _chapters[_controller.currentChapterIndex],
      text: text,
      start: start,
      end: end,
      noteService: ref.read(noteServiceProvider),
      onCreated: () {
        if (mounted) _invalidateNoteProviders();
      },
    );
    if (mounted) _invalidateNoteProviders();
  }

  Future<void> _handleAnnotationTap(int noteId) async {
    final service = ref.read(noteServiceProvider);
    final note = await service.getNoteById(noteId);
    if (note == null || !mounted) return;
    final wasPlainHighlight =
        note.type == 'highlight' && !(note.content?.trim().isNotEmpty ?? false);
    await ReaderOverlays.showAnnotationSheet(
      context,
      note: note,
      onColorChanged: (color) async {
        await service.updateNote(
          noteId: note.id,
          color: color.storageValue,
        );
        if (mounted) _invalidateNoteProviders();
      },
      onEdit: () async {
        if (!mounted) return;
        await Navigator.of(context, rootNavigator: true).push<void>(
          GlassPageRoute(builder: (_) => NoteEditor(noteId: note.id)),
        );
        if (mounted) _invalidateNoteProviders();
      },
      onDelete: () async {
        await service.deleteNote(note.id);
        if (!mounted) return;
        _invalidateNoteProviders();
        _showReaderMessage(wasPlainHighlight ? '已删除划线' : '已删除笔记');
      },
    );
  }

  Future<void> _handleVocabulary(
    String selectedText,
    int startOffset,
    int _,
  ) async {
    await _openVocabulary(
      selectedText,
      startOffset,
      _controller.currentChapterIndex,
    );
  }

  Future<void> _handlePdfVocabulary(
    String selectedText,
    int pageIndex,
  ) async {
    if (pageIndex < 0 || pageIndex >= _chapters.length) return;
    await _loadPdfPageContent(pageIndex);
    if (!mounted) return;
    await _openVocabulary(selectedText, 0, pageIndex);
  }

  Future<void> _handlePdfNote(
    String selectedText,
    int pageIndex,
  ) async {
    if (!mounted || pageIndex < 0 || pageIndex >= _chapters.length) return;
    final quote = selectedText.trim();
    if (quote.isEmpty) return;
    final noteService = ref.read(noteServiceProvider);
    final noteId = await noteService.createNote(
      bookId: widget.bookId,
      chapterId: _chapters[pageIndex].id,
      type: 'note',
      selectedText: quote,
      content: '',
      pageNumber: pageIndex,
    );
    if (!mounted) return;
    _invalidateNoteProviders();
    await Navigator.of(context, rootNavigator: true).push<void>(
      GlassPageRoute(builder: (_) => NoteEditor(noteId: noteId)),
    );
    if (mounted) _invalidateNoteProviders();
  }

  Future<void> _handlePdfAi(
    String selectedText,
    int pageIndex,
  ) async {
    if (!mounted || pageIndex < 0 || pageIndex >= _chapters.length) return;
    final quote = selectedText.trim();
    if (quote.isEmpty) return;
    await _loadPdfPageContent(pageIndex);
    if (!mounted) return;
    _showAiPanel(null, quote);
  }

  Future<void> _openVocabulary(
    String selectedText,
    int startOffset,
    int chapterIndex,
  ) async {
    final leadingWhitespace =
        selectedText.length - selectedText.trimLeft().length;
    final term = selectedText.trim();
    if (term.isEmpty || _chapters.isEmpty) return;
    if (term.length > VocabularyService.maxTermLength) {
      _showReaderMessage('选中文本过长，请选择不超过 200 个字符的词语或短语。');
      return;
    }

    if (chapterIndex < 0 || chapterIndex >= _chapterContents.length) return;
    final content = _chapterStore.readableTextAt(chapterIndex);
    final resolvedStart = ReaderChapterStore.resolveSelectionOffset(
      content,
      term,
      startOffset + leadingWhitespace,
    );
    final resolvedEnd =
        (resolvedStart + term.length).clamp(0, content.length).toInt();
    final sentences = SentenceSplitter.split(content);
    final sentenceIndex =
        SentenceSplitter.findSentenceIndex(sentences, resolvedStart);
    final contextText =
        sentenceIndex < 0 ? null : sentences[sentenceIndex].text.trim();

    final saved = await VocabularyLookupSheet.show(
      context,
      service: ref.read(vocabularyServiceProvider),
      dictionaryService: ref.read(dictionaryServiceProvider),
      bookId: widget.bookId,
      chapterId: _chapters[chapterIndex].id,
      term: term,
      contextText: contextText,
      positionStart: resolvedStart,
      positionEnd: resolvedEnd,
      onOccurrenceTap: (locator) {
        unawaited(_applyLocator(locator, recordHistory: true));
      },
    );
    if (saved == true && mounted) {
      _showReaderMessage('已加入生词本。');
    }
  }

  void _handleTranslation(String selectedText) {
    final text = selectedText.trim();
    if (text.isEmpty) return;
    if (text.length > TranslationService.maxTextLength) {
      _showReaderMessage('选中文本过长，请选择不超过 5000 个字符的内容。');
      return;
    }
    final settings = ref.read(translationSettingsProvider);
    if (!settings.enabled) {
      _showReaderMessage('请先在设置中启用在线翻译。');
      return;
    }
    unawaited(
      TranslationSheet.show(
        context,
        service: ref.read(translationServiceProvider),
        text: text,
        targetLanguage: settings.targetLanguage,
      ),
    );
  }

  Future<void> _handleTranslationToolTap() async {
    final settings = ref.read(translationSettingsProvider);
    if (settings.enabled) {
      _controller.setToolbarVisible(false);
      _showReaderMessage('长按选择正文，然后点击“翻译”。');
      return;
    }

    final openSettings = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('启用在线翻译'),
        content: const Text(
          '翻译只会在你选中文字并点击“翻译”后触发。选中的正文将发送给在线翻译服务，可能产生流量或供应商费用。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('open-translation-settings'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('前往设置'),
          ),
        ],
      ),
    );
    if (openSettings != true || !mounted) return;

    await Navigator.of(context).push(
      GlassPageRoute<void>(
        builder: (_) => const TranslationSettingsPage(),
      ),
    );
  }

  void _syncTtsPronunciationRules(List<TextCleanupRule> rules) {
    final tts = ref.read(ttsServiceProvider);
    // display 与 both 规则已在正文净化阶段作用于传入 TTS 的 readableText，
    // 这里只将 tts 专属规则交给朗读引擎预处理，避免 both 规则被重复执行。
    final ttsOnly = [
      for (final rule in rules)
        if (rule.enabled && rule.scope == TextCleanupScope.tts) rule,
    ];
    if (ttsOnly.isEmpty) {
      _lastSyncedTtsRules = const [];
      _ttsSpeechPreprocessor = null;
      tts.clearSpeechPreprocessor(owner: _ttsCoordinator);
      return;
    }
    if (_lastSyncedTtsRules == null ||
        _ttsSpeechPreprocessor == null ||
        !_rulesEqual(_lastSyncedTtsRules!, ttsOnly)) {
      final snapshot = List<TextCleanupRule>.unmodifiable(ttsOnly);
      _lastSyncedTtsRules = snapshot;
      _ttsSpeechPreprocessor =
          (text) => TextCleanupService.applyWithOffsetMap(text, snapshot);
    }
    tts.setMappedSpeechPreprocessor(
      _ttsSpeechPreprocessor,
      owner: _ttsCoordinator,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<List<TextCleanupRule>>(
      effectiveTtsPronunciationRulesProvider(widget.bookId),
      (_, rules) => _syncTtsPronunciationRules(rules),
    );
    ref.listen(
      preferencesProvider.select((p) => p.readerLandscape),
      (_, __) => _applyReaderOrientation(ref.read(preferencesProvider)),
    );
    ref.listen(
      preferencesProvider.select((p) => p.volumeKeyTurnPage),
      (_, __) => _syncVolumeKeyInterception(),
    );
    ref.listen(
      preferencesProvider.select((p) => p.autoScrollSpeed),
      (_, __) {
        if (_autoScrollActive &&
            !_autoScrollPaused &&
            _controller.readingMode == ReadingMode.page) {
          _restartAutoScrollPagedTimer();
        }
      },
    );
    ref.listen(
      ttsServiceProvider.select(
        (tts) => (isPlaying: tts.isPlaying, isPaused: tts.isPaused),
      ),
      (_, __) => _syncVolumeKeyInterception(),
    );
    // 正文纸张独立于全局主题：想黑底白字读书，不必把书架和设置页一起变暗。
    // 覆盖整棵子树而不是只染正文——工具栏、目录面板、快捷设置都从
    // colorScheme 取色，一起换才不会出现「黑底正文弹出白色目录」。
    final paperTheme = readerThemeFor(
      Theme.of(context),
      ref.watch(preferencesProvider.select((p) => p.readerPaper)),
    );

    // 背景画在纸张主题里，底色就是纸张色；装饰层（插画 / 自选图）和别的页面
    // 一样按全局浓度叠上去。Scaffold 本身透明（AppTheme 统一给的）。推入本页
    // 的 GlassPageRoute 不再画它那层背景（paintsOwnBackground），所以加载中、
    // 出错的那几屏也得在这层里面，不然就是黑屏上一个转圈。
    return Theme(
      data: paperTheme,
      child: PreferredAppBackground(
        animationEnabled: false,
        child: _buildContent(
          context,
          isDarkPaper: paperTheme.brightness == Brightness.dark,
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context, {
    required bool isDarkPaper,
  }) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('阅读')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32.0),
            child: GlassContainer.stable(
              padding: const EdgeInsets.all(24),
              child: EmptyState(
                icon: Icons.error_outline,
                title: '加载失败',
                subtitle: _error!,
                // 打开书失败最常见的原因是文件被外部挪走或占用，都是重试
                // 一次就可能好的。没有这个按钮就只能退出去重新点一次书。
                action: FilledButton.icon(
                  onPressed: () {
                    setState(() {
                      _error = null;
                      _loading = true;
                    });
                    unawaited(_loadData());
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (_chapters.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('阅读')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(32.0),
            child: GlassContainer.stable(
              padding: EdgeInsets.all(24),
              child: EmptyState(
                icon: Icons.menu_book_outlined,
                title: '没有章节内容',
                subtitle: '该书籍可能格式不支持或文件已损坏',
              ),
            ),
          ),
        ),
      );
    }

    final readerState = ref.watch(
      readerControllerProvider(widget.bookId).select(
        (controller) => (
          chapterIndex: controller.currentChapterIndex,
          readingMode: controller.readingMode,
          ttsHighlight: controller.ttsHighlight,
        ),
      ),
    );
    final safeChapterIndex =
        readerState.chapterIndex.clamp(0, _chapters.length - 1).toInt();
    final chapter = _chapters[safeChapterIndex];
    final rawContent = safeChapterIndex < _chapterContents.length
        ? _chapterContents[safeChapterIndex]
        : '';
    final cleanupRules =
        ref.watch(effectiveTextCleanupRulesProvider(widget.bookId));
    final cleanedChapter = _cleanedChapterAt(
      safeChapterIndex,
      rawContent,
      cleanupRules,
    );

    final ttsPlaybackState = ref.watch(
      ttsServiceProvider.select(
        (tts) => (isPlaying: tts.isPlaying, isPaused: tts.isPaused),
      ),
    );
    final overlayPreferences = ref.watch(
      effectiveBookReadingPreferencesProvider(widget.bookId).select(
        (preferences) => (
          brightness: preferences.readingBrightness,
          gestureEnabled: preferences.brightnessGestureEnabled,
          lineFocusEnabled: preferences.lineFocusEnabled,
          lineFocusLineCount: preferences.lineFocusLineCount,
          lineFocusLineHeight: preferences.fontSize * preferences.lineHeight,
          lineFocusDimAmount: preferences.lineFocusDimAmount,
          tapToTurnPage: preferences.tapToTurnPage,
          tapZoneMode: preferences.tapZoneMode,
          footerShowTime: preferences.footerShowTime,
          footerShowBattery: preferences.footerShowBattery,
          footerShowRemaining: preferences.footerShowRemaining,
          autoScrollSpeed: preferences.autoScrollSpeed,
        ),
      ),
    );
    final translationEnabled = ref.watch(
      translationSettingsProvider.select((settings) => settings.enabled),
    );

    return PopScope<void>(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          unawaited(_exitReader());
        }
      },
      child: Scaffold(
        body: ImmersiveReaderShell(
          controller: _controller,
          readerTapExclusionKeys: [
            _nextChapterButtonKey,
            if (_autoScrollActive) _autoScrollBarKey,
          ],
          readingBrightness: overlayPreferences.brightness,
          brightnessGestureEnabled: overlayPreferences.gestureEnabled,
          footerShowTime: overlayPreferences.footerShowTime,
          footerShowBattery: overlayPreferences.footerShowBattery,
          footerShowRemaining: overlayPreferences.footerShowRemaining,
          footerRemainingLabel: _computeFooterRemainingLabel(
            safeChapterIndex,
            cleanedChapter.readableText,
            readerState.readingMode,
          ),
          lineFocusEnabled: overlayPreferences.lineFocusEnabled,
          lineFocusLineCount: overlayPreferences.lineFocusLineCount,
          lineFocusLineHeight: overlayPreferences.lineFocusLineHeight,
          lineFocusDimAmount: overlayPreferences.lineFocusDimAmount,
          onTapLeftZone: readerState.readingMode == ReadingMode.page &&
                  _book?.format != 'pdf' &&
                  overlayPreferences.tapToTurnPage
              ? () => _handleTapTurnPage(-1)
              : null,
          onTapRightZone: readerState.readingMode == ReadingMode.page &&
                  _book?.format != 'pdf' &&
                  overlayPreferences.tapToTurnPage
              ? () => _handleTapTurnPage(1)
              : null,
          tapZoneMode: overlayPreferences.tapZoneMode,
          onBrightnessChanged: (value) {
            ref
                .read(preferencesProvider.notifier)
                .updateReadingBrightness(value);
          },
          autoScrollBar: _autoScrollActive
              ? KeyedSubtree(
                  key: _autoScrollBarKey,
                  child: ReaderAutoScrollBar(
                    isPaused: _autoScrollPaused,
                    isPagedMode: readerState.readingMode == ReadingMode.page,
                    speed: overlayPreferences.autoScrollSpeed,
                    onTogglePause: () =>
                        _setAutoScrollPaused(!_autoScrollPaused),
                    onSpeedChanged: (speed) {
                      ref
                          .read(preferencesProvider.notifier)
                          .updateAutoScrollSpeed(speed);
                    },
                    onStop: _stopAutoScroll,
                  ),
                )
              : null,
          toolbarBuilder: () => ReaderToolbar(
            onBack: _exitReader,
            chapterTitle: chapter.title,
            currentChapter: safeChapterIndex,
            totalChapters: _chapters.length,
            scrollPosition: _controller.scrollPosition,
            scrollPositionListenable: _controller.scrollPositionListenable,
            isExpanded: _controller.toolbarExpanded,
            onToggleExpanded: _controller.toggleToolbarExpanded,
            onHide: () => _controller.setToolbarVisible(false),
            onToc: _showToc,
            onSearch: () => unawaited(_showInBookSearch()),
            isBookmarked: _isBookmarked,
            onBookmark: _toggleBookmark,
            onAi: () => _showAiPanel(null),
            translationEnabled: translationEnabled,
            onTranslation: () => unawaited(_handleTranslationToolTap()),
            onSettings: () => _showQuickSettings(),
            onPrevious: _goToPrevious,
            onNext: _goToNext,
            onHistoryBack:
                _navigationHistory.canGoBack ? _goBackInHistory : null,
            onHistoryForward:
                _navigationHistory.canGoForward ? _goForwardInHistory : null,
            onTts: () {
              final tts = ref.read(ttsServiceProvider);
              if (!tts.isPlaying && !tts.isPaused) {
                // 不等开读：外部语音服务要等第一段合成回来，面板先弹出来，
                // 读没读起来、出了什么错都在面板里看得到。
                unawaited(_ttsCoordinator.startFromReadingPosition());
              }
              _showTtsPanel(cleanedChapter.readableText);
            },
          ),
          readerBody: Stack(
            children: [
              Positioned.fill(
                child: _buildReaderWithChapterTransition(
                  cleanedChapter.displayContent,
                  chapter,
                  readableContent: cleanedChapter.readableText,
                  readingMode: readerState.readingMode,
                  ttsHighlight: readerState.ttsHighlight,
                  isDarkPaper: isDarkPaper,
                ),
              ),
              _buildNextChapterButton(safeChapterIndex),
            ],
          ),
          ttsMiniPlayer:
              (ttsPlaybackState.isPlaying || ttsPlaybackState.isPaused)
                  ? TtsMiniPlayer(
                      content: cleanedChapter.readableText,
                      onTap: () => _showTtsPanel(cleanedChapter.readableText),
                    )
                  : null,
        ),
      ),
    );
  }

  Widget _buildReaderWithChapterTransition(
    String content,
    Chapter chapter, {
    required String readableContent,
    required ReadingMode readingMode,
    required TtsHighlight? ttsHighlight,
    required bool isDarkPaper,
  }) {
    final reader = _buildReaderWidget(
      content,
      chapter,
      readableContent: readableContent,
      readingMode: readingMode,
      ttsHighlight: ttsHighlight,
      isDarkPaper: isDarkPaper,
    );

    if (readingMode != ReadingMode.page || _book?.format == 'pdf') {
      return reader;
    }

    return ChapterTransition(
      chapterKey: ValueKey<String>('page-reader-${chapter.id}'),
      direction: _chapterTransitionDirection >= 0 ? 1.0 : -1.0,
      child: reader,
    );
  }

  ReaderScrollController _getScrollController(int chapterIndex) {
    return _scrollControllers.putIfAbsent(
      chapterIndex,
      () => ReaderScrollController(
        onReadingPositionChanged: (position) {
          // 回报在布局之后才发，换章那一帧旧章的回报不能记到新章头上。
          if (chapterIndex == _controller.currentChapterIndex) {
            _onScrollUpdate(position);
          }
        },
      ),
    );
  }

  /// 空章节不是「还在加载」：给一句说明和下一步出口，而不是一直转圈。
  Widget _buildEmptyChapter(Chapter chapter, int chapterIndex) {
    final hasNext = chapterIndex < _chapters.length - 1;
    final hasPrevious = chapterIndex > 0;
    return EmptyState(
      icon: Icons.article_outlined,
      title: '本章暂无正文',
      subtitle: hasNext
          ? '「${chapter.title}」标题后没有内容，可以继续翻到下一章。'
          : '「${chapter.title}」标题后没有内容，这已经是最后一章。',
      action: hasNext
          ? FilledButton.icon(
              onPressed: _goToNext,
              icon: const Icon(Icons.arrow_forward),
              label: const Text('下一章'),
            )
          : hasPrevious
              ? OutlinedButton.icon(
                  onPressed: _goToPreviousAtEnd,
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('上一章'),
                )
              : null,
    );
  }

  Widget _buildReaderWidget(
    String content,
    Chapter chapter, {
    required String readableContent,
    required ReadingMode readingMode,
    required TtsHighlight? ttsHighlight,
    required bool isDarkPaper,
  }) {
    final chapterIndex =
        _controller.currentChapterIndex.clamp(0, _chapters.length - 1).toInt();
    final readingPreferences =
        ref.watch(effectiveBookReadingPreferencesProvider(widget.bookId));
    final translationEnabled =
        ref.watch(translationSettingsProvider.select((value) => value.enabled));

    if (_book!.format == 'pdf') {
      return PdfReader(
        key: _pdfReaderKey,
        filePath: _book!.filePath,
        initialPage: chapterIndex,
        cropAmount: readingPreferences.pdfCropAmount,
        contrast: readingPreferences.pdfContrast,
        invertColors: isDarkPaper && readingPreferences.pdfInvertInDarkMode,
        enableDoublePage: readingPreferences.pdfPageLayout == 'double',
        onNoteAction: (text, pageIndex) =>
            unawaited(_handlePdfNote(text, pageIndex)),
        onVocabularyAction: (text, pageIndex) =>
            unawaited(_handlePdfVocabulary(text, pageIndex)),
        onTranslateAction:
            translationEnabled ? (text, _) => _handleTranslation(text) : null,
        onAiAction: (text, pageIndex) =>
            unawaited(_handlePdfAi(text, pageIndex)),
        onPageChanged: (pageIndex) {
          if (mounted && pageIndex != _controller.currentChapterIndex) {
            _stopTtsForManualChapterNavigation();
            unawaited(_saveProgress());
            _controller.setCurrentChapterIndex(pageIndex);
            _controller.setCurrentChapterId(_chapters[pageIndex].id);
            unawaited(_loadPdfPageContent(pageIndex));
          }
        },
      );
    }

    if (content.isEmpty) {
      if (!_chapterStore.emptyChapterIndexes.contains(chapterIndex)) {
        return const Center(child: CircularProgressIndicator());
      }
      return _buildEmptyChapter(chapter, chapterIndex);
    }

    final bookNotes =
        ref.watch(notesForBookProvider(widget.bookId)).valueOrNull ??
            const <Note>[];
    final chapterAnnotations = resolveChapterAnnotations(
      bookNotes,
      chapter.id,
      readableContent,
    );

    final isEpub = _book!.format == 'epub';
    if (readingMode == ReadingMode.page) {
      return PagedReader(
        key: ValueKey('${chapter.id}_$readingMode'),
        controller: _pagedReaderController,
        content: readableContent,
        htmlContent: isEpub ? content : null,
        chapterTitle: chapter.title,
        fontSize: readingPreferences.fontSize,
        lineHeight: readingPreferences.lineHeight,
        margin: readingPreferences.margin,
        fontFamily: readingPreferences.fontFamily,
        paragraphSpacing: readingPreferences.paragraphSpacing,
        letterSpacing: readingPreferences.letterSpacing,
        wordSpacing: readingPreferences.wordSpacing,
        boldText: readingPreferences.boldText,
        textAlign: readingPreferences.textAlignment == 'justify'
            ? TextAlign.justify
            : TextAlign.start,
        paragraphIndent: readingPreferences.paragraphIndent,
        topContentPadding: readingPreferences.topContentPadding,
        chinesePunctuationOptimization:
            readingPreferences.chinesePunctuationOptimization,
        twoColumnMode: readingPreferences.twoColumnMode,
        pageTurnEffect: readingPreferences.pageTurnEffect,
        initialPosition: _controller.scrollPosition,
        onPositionChanged: _onPagePositionChanged,
        onPageChanged: (pageIndex) {
          if (_pagedChapterIndex != chapterIndex ||
              _currentPagedPage != pageIndex) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (_pagedChapterIndex != chapterIndex ||
                  _currentPagedPage != pageIndex) {
                setState(() {
                  _pagedChapterIndex = chapterIndex;
                  _currentPagedPage = pageIndex;
                });
              }
            });
          }
        },
        onPaginated: (starts) {
          _ttsCoordinator.onPagesLaidOut(
            chapterIndex,
            readableContent,
            starts,
          );
          if (_pagedChapterIndex != chapterIndex ||
              _totalPagedPages != starts.length) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              setState(() {
                final switchedChapter = _pagedChapterIndex != chapterIndex;
                _pagedChapterIndex = chapterIndex;
                _totalPagedPages = starts.length;
                if (switchedChapter) {
                  _currentPagedPage = 0;
                }
                if (_currentPagedPage >= starts.length && starts.isNotEmpty) {
                  _currentPagedPage = starts.length - 1;
                }
              });
            });
          }
        },
        onAdvanceBeyondLast: chapterIndex < _chapters.length - 1
            ? _goToNext
            : (_hasBoundBookSource() ? _promptSyncAtLastChapter : null),
        onRetreatBeforeFirst: chapterIndex > 0 ? _goToPreviousAtEnd : null,
        onAiAction: (text) => _showAiPanel(null, text),
        onTranslateAction: translationEnabled ? _handleTranslation : null,
        onTtsAction: _ttsCoordinator.startFromSelection,
        onReadPassageAction: _openReadPassage,
        onVocabularyAction: _handleVocabulary,
        onHighlightAction: _handleHighlight,
        onNoteAction: _handleNote,
        locatorHighlightStart: _locatorHighlightStart,
        locatorHighlightEnd: _locatorHighlightEnd,
        ttsHighlight: ttsHighlight,
        annotations: chapterAnnotations,
        onAnnotationTap: (id) {
          _markInlineTapHandled();
          unawaited(_handleAnnotationTap(id));
        },
        onLinkTap: isEpub
            ? (link) {
                _markInlineTapHandled();
                unawaited(_handleEpubLink(link));
              }
            : null,
        onImageTap: isEpub
            ? (src) {
                _markInlineTapHandled();
                unawaited(_previewEpubImage(chapterIndex, src));
              }
            : null,
      );
    }

    if (isEpub) {
      return EpubReader(
        key: ValueKey(chapter.id),
        content: content,
        chapterTitle: chapter.title,
        fontSize: readingPreferences.fontSize,
        lineHeight: readingPreferences.lineHeight,
        margin: readingPreferences.margin,
        fontFamily: readingPreferences.fontFamily,
        paragraphSpacing: readingPreferences.paragraphSpacing,
        letterSpacing: readingPreferences.letterSpacing,
        wordSpacing: readingPreferences.wordSpacing,
        boldText: readingPreferences.boldText,
        textAlign: readingPreferences.textAlignment == 'justify'
            ? TextAlign.justify
            : TextAlign.start,
        paragraphIndent: readingPreferences.paragraphIndent,
        topContentPadding: readingPreferences.topContentPadding,
        chinesePunctuationOptimization:
            readingPreferences.chinesePunctuationOptimization,
        scrollController: _getScrollController(chapterIndex),
        ttsHighlight: ttsHighlight,
        onAiAction: (text) => _showAiPanel(null, text),
        onTranslateAction: translationEnabled ? _handleTranslation : null,
        onTtsAction: _ttsCoordinator.startFromSelection,
        onReadPassageAction: _openReadPassage,
        onVocabularyAction: _handleVocabulary,
        onHighlightAction: _handleHighlight,
        onNoteAction: _handleNote,
        locatorHighlightStart: _locatorHighlightStart,
        locatorHighlightEnd: _locatorHighlightEnd,
        onLinkTap: (link) => unawaited(_handleEpubLink(link)),
        imageLoader: (src) => _chapterStore.loadEpubImage(chapterIndex, src),
        annotations: chapterAnnotations,
        onAnnotationTap: (id) => unawaited(_handleAnnotationTap(id)),
      );
    } else {
      return TxtReader(
        key: ValueKey(chapter.id),
        content: content,
        chapterTitle: chapter.title,
        fontSize: readingPreferences.fontSize,
        lineHeight: readingPreferences.lineHeight,
        margin: readingPreferences.margin,
        fontFamily: readingPreferences.fontFamily,
        paragraphSpacing: readingPreferences.paragraphSpacing,
        letterSpacing: readingPreferences.letterSpacing,
        wordSpacing: readingPreferences.wordSpacing,
        boldText: readingPreferences.boldText,
        textAlign: readingPreferences.textAlignment == 'justify'
            ? TextAlign.justify
            : TextAlign.start,
        paragraphIndent: readingPreferences.paragraphIndent,
        topContentPadding: readingPreferences.topContentPadding,
        chinesePunctuationOptimization:
            readingPreferences.chinesePunctuationOptimization,
        scrollController: _getScrollController(chapterIndex),
        ttsHighlight: ttsHighlight,
        onAiAction: (text) => _showAiPanel(null, text),
        onTranslateAction: translationEnabled ? _handleTranslation : null,
        onTtsAction: _ttsCoordinator.startFromSelection,
        onReadPassageAction: _openReadPassage,
        onVocabularyAction: _handleVocabulary,
        onHighlightAction: _handleHighlight,
        onNoteAction: _handleNote,
        locatorHighlightStart: _locatorHighlightStart,
        locatorHighlightEnd: _locatorHighlightEnd,
        annotations: chapterAnnotations,
        onAnnotationTap: (id) => unawaited(_handleAnnotationTap(id)),
      );
    }
  }

  Widget _buildNextChapterButton(int chapterIndex) {
    if ((_book?.format ?? '') == 'pdf' ||
        _controller.readingMode == ReadingMode.page) {
      return const SizedBox.shrink();
    }
    final isLastChapter = chapterIndex >= _chapters.length - 1;
    final showRemoteSync = isLastChapter && _hasBoundBookSource();
    if (isLastChapter && !showRemoteSync) {
      return const SizedBox.shrink();
    }

    final nextChapter = isLastChapter ? null : _chapters[chapterIndex + 1];
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return ValueListenableBuilder<double>(
          valueListenable: _controller.scrollPositionListenable,
          builder: (context, position, _) {
            final visible = position >= 0.98 && !_controller.toolbarVisible;
            final theme = Theme.of(context);
            return IgnorePointer(
              ignoring: !visible,
              child: SafeArea(
                minimum: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: AnimatedSlide(
                    offset: visible ? Offset.zero : const Offset(0, 0.2),
                    duration: const Duration(milliseconds: 180),
                    child: AnimatedOpacity(
                      opacity: visible ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Material(
                        key: visible ? _nextChapterButtonKey : null,
                        color: theme.colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(20),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: showRemoteSync
                              ? (_syncingRemoteBook
                                  ? null
                                  : () => unawaited(
                                        _syncCurrentBookFromSource(),
                                      ))
                              : _goToNext,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (showRemoteSync && _syncingRemoteBook)
                                  const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                else
                                  Icon(
                                    showRemoteSync
                                        ? Icons.cloud_sync_outlined
                                        : Icons.arrow_forward_rounded,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                const SizedBox(width: 10),
                                ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 260),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        showRemoteSync
                                            ? '已读完当前最新章'
                                            : '继续阅读下一章',
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        showRemoteSync
                                            ? (_syncingRemoteBook
                                                ? '正在检查新章…'
                                                : '点击检查在线新章')
                                            : nextChapter!.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showQuickSettings() {
    final activeCleanupCount =
        ref.read(effectiveAllCleanupRulesProvider(widget.bookId)).length;
    unawaited(
      showQuickSettingsPanel(
        context,
        ref,
        bookId: widget.bookId,
        isPdf: _book?.format == 'pdf',
        currentMode: _controller.readingMode,
        onModeChanged: _changeReadingMode,
        activeCleanupRuleCount: activeCleanupCount,
        onOpenTextCleanup:
            _book?.format == 'pdf' ? null : _openTextCleanupSheet,
        autoScrollActive: _autoScrollActive,
        onToggleAutoScroll: _book?.format == 'pdf' ? null : _toggleAutoScroll,
      ),
    );
  }

  void _changeReadingMode(ReadingMode mode) {
    if (mode == _controller.readingMode) return;

    final chapterIndex = _controller.currentChapterIndex;
    final anchor = _controller.scrollPosition;
    _scrollDebounce?.cancel();
    _cancelPositionRestore();
    _controller.setScrollPosition(anchor);

    unawaited(_saveProgress());
    _controller.setReadingMode(mode);

    if (mode == ReadingMode.scroll) {
      // 滚动模式没有页，朗读单位不用再按页断开。
      _ttsCoordinator.clearPageBreaks();
      // 两种模式的位置都是字符比例，滚动阅读器挂上后直接定位到同一个字。
      _restoreChapterPosition(chapterIndex, anchor);
    } else {
      _scheduleProgressSave(const Duration(milliseconds: 200));
    }

    if (_autoScrollActive && !_autoScrollPaused) {
      _startAutoScrollEngine();
    }
  }
}
