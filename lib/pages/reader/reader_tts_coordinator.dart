import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../database/daos/book_tts_settings_dao.dart';
import '../../models/tts_highlight.dart';
import '../../services/tts_media_session.dart';
import '../../services/tts_playback_checkpoint_store.dart';
import '../../services/tts_service.dart';
import '../../utils/sentence_splitter.dart';
import 'format_reader.dart';
import 'reader_chapter_store.dart';
import 'reader_controller.dart';

/// 阅读页的 TTS 协调器：管理朗读起点计算、翻页分页断点、按书设置持久化、
/// 断点续读检查点、媒体通知栏同步以及跨章连续朗读状态机。
class ReaderTtsCoordinator {
  final int bookId;
  final ReaderController controller;
  final ReaderChapterStore chapterStore;
  final TTSService ttsService;
  final TtsMediaSession? mediaSession;
  final TtsPlaybackCheckpointStore checkpointStore;
  final BookTtsSettingsDao bookTtsSettingsDao;
  final SharedPreferences sharedPreferences;

  final bool Function() isMounted;
  final Future<void> Function() onSaveProgress;
  final void Function(int targetIndex) onSwitchToChapter;
  final void Function(int targetIndex) onPdfJumpToPage;
  final void Function(int chapterIndex, double position)
      onRestoreChapterPosition;
  final VoidCallback onContentUpdated;
  final void Function(int chapterIndex, int start, int end)
      onRevealScrollHighlight;
  final ({bool isAtTop, int? centerCharOffset})? Function(int chapterIndex)
      getScrollMetrics;
  final Future<void> Function() waitEndOfFrame;
  final void Function(String message, {Duration? duration}) onMessage;
  final Future<bool> Function(String chapterTitle, int percent)
      onConfirmResumeCheckpoint;
  final void Function(String content) onShowTtsPanel;
  final String Function(int chapterIndex)? getReadableText;
  final VoidCallback? onSyncSpeechPreprocessor;

  /// 翻页模式下当前章各页的起点，听书从屏幕正中开始读时用。
  List<int> _pageStarts = const [];
  int _pageStartsChapter = -1;
  bool _chapterTransitionInProgress = false;
  int _chapterTransitionRevision = 0;
  Future<void>? _bookTtsSettingsLoad;
  TTSSleepTimerOption _bookSleepTimerOption = TTSSleepTimerOption.off;
  Timer? _checkpointTimer;
  bool _checkpointPromptShown = false;

  ReaderTtsCoordinator({
    required this.bookId,
    required this.controller,
    required this.chapterStore,
    required this.ttsService,
    required this.mediaSession,
    required this.checkpointStore,
    required this.bookTtsSettingsDao,
    required this.sharedPreferences,
    required this.isMounted,
    required this.onSaveProgress,
    required this.onSwitchToChapter,
    required this.onPdfJumpToPage,
    required this.onRestoreChapterPosition,
    required this.onContentUpdated,
    required this.onRevealScrollHighlight,
    required this.getScrollMetrics,
    required this.onMessage,
    required this.onConfirmResumeCheckpoint,
    required this.onShowTtsPanel,
    this.getReadableText,
    this.onSyncSpeechPreprocessor,
    Future<void> Function()? waitEndOfFrame,
  }) : waitEndOfFrame =
            waitEndOfFrame ?? (() => WidgetsBinding.instance.endOfFrame);

  String _readableTextAt(int chapterIndex) =>
      getReadableText?.call(chapterIndex) ??
      chapterStore.readableTextAt(chapterIndex);

  void attach() {
    ttsService.addListener(_handleCheckpointStateChanged);
    mediaSession?.attach(
      tts: ttsService,
      onPreviousChapter: playPreviousChapter,
      onNextChapter: playNextChapter,
      onStartPlayback: startFromReadingPosition,
    );
  }

  void dispose() {
    _checkpointTimer?.cancel();
    _checkpointTimer = null;
    ttsService.removeListener(_handleCheckpointStateChanged);
    mediaSession?.detach(ttsService);
    ttsService.onHighlightChanged = null;
    ttsService.onContentCompleted = null;
    ttsService.clearSpeechPreprocessor(owner: this);
    unawaited(ttsService.stop());
  }

  void onAppBackgrounded() {
    if (ttsService.isPlaying || ttsService.isPaused) {
      _checkpointTimer?.cancel();
      _checkpointTimer = null;
      unawaited(saveCheckpoint());
    }
  }

  Future<void> clearCheckpointOnExit() => checkpointStore.clearForBook(bookId);

  void onPagesLaidOut(int chapterIndex, String text, List<int> starts) {
    if (chapterIndex != controller.currentChapterIndex) return;
    _pageStarts = starts;
    _pageStartsChapter = chapterIndex;
    // 朗读单位不跨页，翻页才跟得上朗读。
    ttsService.setSpeechBreaks(text, starts);
  }

  void clearPageBreaks() {
    _pageStarts = const [];
    _pageStartsChapter = -1;
    ttsService.setSpeechBreaks('', const []);
  }

  void beginLoadBookSettings() {
    _bookTtsSettingsLoad = loadBookSettings();
  }

  Future<void> loadBookSettings() async {
    try {
      final settings = await bookTtsSettingsDao.getForBook(bookId);
      if (!isMounted()) return;
      if (settings == null) {
        final globalRate =
            sharedPreferences.getDouble(TTSService.speechRateStorageKey);
        _bookSleepTimerOption = TTSSleepTimerOption.off;
        await ttsService.resetBookOverrides(globalSpeechRate: globalRate);
        return;
      }

      await ttsService.setSpeechRate(settings.speechRate, persist: false);
      final language = settings.language;
      if (language != null && language.isNotEmpty) {
        await ttsService.setLanguage(language);
      }
      final voiceName = settings.voiceName;
      final voiceLocale = settings.voiceLocale;
      if (voiceName != null && voiceLocale != null) {
        await ttsService.setVoice(
          TTSVoice(name: voiceName, locale: voiceLocale),
        );
      }
      _bookSleepTimerOption =
          ttsSleepTimerOptionFromStorage(settings.sleepTimerOption);
      ttsService.restoreSleepTimerPreference(_bookSleepTimerOption);
    } catch (error, stackTrace) {
      developer.log(
        'Failed to load per-book TTS settings',
        name: 'reader.tts',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> prepareForPlayback() async {
    onSyncSpeechPreprocessor?.call();
    final loading = _bookTtsSettingsLoad;
    if (loading != null) await loading;
    if (ttsService.sleepTimerOption == TTSSleepTimerOption.off &&
        ttsService.preferredSleepTimerOption != TTSSleepTimerOption.off) {
      ttsService.activatePreferredSleepTimer();
    }
  }

  Future<void> updateSpeechRate(double rate) async {
    await ttsService.setSpeechRate(rate, persist: false);
    await _saveBookSettingsWithFeedback();
  }

  Future<void> updateLanguage(String language) async {
    final changed = await ttsService.setLanguage(language);
    if (!changed) {
      onMessage('系统语音引擎不支持该语言。');
      return;
    }
    await _saveBookSettingsWithFeedback();
    await ttsService.applyPlaybackSettings();
  }

  Future<void> updateVoice(TTSVoice? voice) async {
    final changed = await ttsService.setVoice(voice);
    if (!changed) {
      onMessage(ttsService.lastError ?? '系统语音引擎无法切换到该声音。');
      return;
    }
    await _saveBookSettingsWithFeedback();
    await ttsService.applyPlaybackSettings();
  }

  Future<void> updateSleepTimer(TTSSleepTimerOption option) async {
    _bookSleepTimerOption = option;
    ttsService.setSleepTimer(option);
    await _saveBookSettingsWithFeedback();
  }

  Future<void> resetBookSettings() async {
    try {
      await bookTtsSettingsDao.reset(bookId);
      final globalRate =
          sharedPreferences.getDouble(TTSService.speechRateStorageKey);
      _bookSleepTimerOption = TTSSleepTimerOption.off;
      await ttsService.resetBookOverrides(globalSpeechRate: globalRate);
      await ttsService.applyPlaybackSettings();
      onMessage('已恢复全局 TTS 设置。');
    } catch (error) {
      onMessage('恢复全局 TTS 设置失败：$error');
    }
  }

  Future<void> _persistBookSettings() async {
    final voice = ttsService.voice;
    await bookTtsSettingsDao.save(
      bookId: bookId,
      language: ttsService.language,
      voiceName: voice?.name,
      voiceLocale: voice?.locale,
      speechRate: ttsService.speechRate,
      sleepTimerOption: _bookSleepTimerOption.name,
    );
  }

  Future<void> _saveBookSettingsWithFeedback() async {
    try {
      await _persistBookSettings();
    } catch (error) {
      onMessage('保存本书 TTS 设置失败：$error');
    }
  }

  void _handleCheckpointStateChanged() {
    if (ttsService.currentText.isEmpty || chapterStore.chapters.isEmpty) return;
    if (ttsService.isPlaying) {
      _checkpointTimer ??= Timer(const Duration(seconds: 5), () {
        _checkpointTimer = null;
        unawaited(saveCheckpoint());
      });
      return;
    }

    _checkpointTimer?.cancel();
    _checkpointTimer = null;
    if (ttsService.isPaused || ttsService.status == TTSStatus.error) {
      unawaited(saveCheckpoint());
      return;
    }
    if (ttsService.status == TTSStatus.ready &&
        (ttsService.progress <= 0 || ttsService.progress >= 1)) {
      unawaited(checkpointStore.clearForBook(bookId));
    }
  }

  Future<void> saveCheckpoint() async {
    final chapterIndex = controller.currentChapterIndex;
    final text = ttsService.currentText;
    if (chapterIndex < 0 ||
        chapterIndex >= chapterStore.chapters.length ||
        text.isEmpty ||
        ttsService.progress >= 1) {
      return;
    }
    await checkpointStore.save(
      TtsPlaybackCheckpoint(
        bookId: bookId,
        chapterId: chapterStore.chapters[chapterIndex].id,
        characterOffset: ttsService.currentOffset,
        updatedAt: DateTime.now().toUtc(),
      ),
    );
  }

  Future<void> offerResumeCheckpoint() async {
    if (_checkpointPromptShown || ttsService.isPlaying || ttsService.isPaused) {
      return;
    }
    final checkpoint = await checkpointStore.load();
    if (!isMounted() ||
        checkpoint == null ||
        checkpoint.bookId != bookId ||
        ttsService.isPlaying ||
        ttsService.isPaused) {
      return;
    }
    _checkpointPromptShown = true;

    final chapterIndex = chapterStore.chapters.indexWhere(
      (chapter) => chapter.id == checkpoint.chapterId,
    );
    if (chapterIndex < 0) {
      await checkpointStore.clear();
      return;
    }

    final wasEmpty = chapterStore.rawContentAt(chapterIndex).isEmpty;
    final rawContent = await chapterStore.ensureChapterLoaded(chapterIndex);
    if (!isMounted()) return;
    if (wasEmpty && rawContent.isNotEmpty) {
      onContentUpdated();
    }
    final readableContent = _readableTextAt(chapterIndex);
    if (readableContent.isEmpty ||
        checkpoint.characterOffset >= readableContent.length) {
      await checkpointStore.clear();
      return;
    }
    if (ttsService.isPlaying || ttsService.isPaused) return;

    final percent =
        ((checkpoint.characterOffset / readableContent.length) * 100)
            .round()
            .clamp(0, 99);
    final shouldResume = await onConfirmResumeCheckpoint(
      chapterStore.chapters[chapterIndex].title,
      percent,
    );
    if (!isMounted()) return;
    if (!shouldResume) {
      await checkpointStore.clear();
      return;
    }
    await playChapter(
      chapterIndex,
      startOffset: checkpoint.characterOffset,
    );
  }

  Future<void> startFromSelection(
    String selectedText,
    int startOffset,
    int endOffset,
  ) async {
    final chapterIndex = controller.currentChapterIndex;
    if (chapterIndex < 0 ||
        chapterIndex >= chapterStore.chapterContents.length) {
      return;
    }
    final content = _readableTextAt(chapterIndex);
    if (content.trim().isEmpty) return;

    final resolvedOffset = ReaderChapterStore.resolveSelectionOffset(
      content,
      selectedText,
      startOffset,
    );
    _attachToChapter();
    await prepareForPlayback();
    if (!isMounted()) return;
    // 面板先弹出来，不等外部语音服务把第一段合成回来；读没读起来、出了
    // 什么错，面板里都看得到。
    onShowTtsPanel(content);
    final started = await ttsService.playFromOffset(content, resolvedOffset);
    if (!started && isMounted()) {
      onMessage(
        ttsService.lastError ?? '无法从所选文本开始朗读。',
        duration: const Duration(seconds: 5),
      );
    }
  }

  /// 从正在看的地方开始朗读。阅读工具栏、朗读面板、通知栏在没有暂停中的
  /// 朗读时按播放都走这里。
  Future<void> startFromReadingPosition() async {
    final chapterIndex = controller.currentChapterIndex;
    if (chapterIndex < 0 ||
        chapterIndex >= chapterStore.chapterContents.length) {
      return;
    }
    await prepareForPlayback();
    if (!isMounted() || chapterIndex != controller.currentChapterIndex) return;
    final content = _readableTextAt(chapterIndex);
    _attachToChapter();
    final started = await ttsService.playFromOffset(
      content,
      ttsStartOffset(content),
    );
    if (!started && isMounted()) {
      onMessage(
        ttsService.lastError ?? '无法启动语音朗读。',
        duration: const Duration(seconds: 5),
      );
    }
  }

  /// 朗读的起点：屏幕正中那一句的句首。还停在章首时从头读，不然一打开
  /// 新章就从半屏之下读起，开头那几段被跳过。
  int ttsStartOffset(String content) {
    if (content.isEmpty) return 0;
    final chapterIndex = controller.currentChapterIndex;
    int? center;
    if (!chapterStore.isPdf) {
      if (controller.readingMode == ReadingMode.scroll) {
        final metrics = getScrollMetrics(chapterIndex);
        if (metrics != null && metrics.isAtTop) return 0;
        center = metrics?.centerCharOffset;
      } else if (_pageStartsChapter == chapterIndex && _pageStarts.isNotEmpty) {
        // 翻页模式记的进度就是当前页第一个字。
        final pageStart = (controller.scrollPosition * content.length).round();
        var page = 0;
        while (page + 1 < _pageStarts.length &&
            _pageStarts[page + 1] <= pageStart) {
          page++;
        }
        if (page == 0) return 0;
        final pageEnd = page + 1 < _pageStarts.length
            ? _pageStarts[page + 1]
            : content.length;
        center = (_pageStarts[page] + pageEnd) ~/ 2;
      }
    }
    center ??= (content.length * controller.scrollPosition).floor();
    if (center <= 0) return 0;
    return SentenceSplitter.sentenceStartAt(
      content,
      center.clamp(0, content.length).toInt(),
    );
  }

  void syncMediaSessionChapter() {
    final book = chapterStore.book;
    final chapterIndex = controller.currentChapterIndex;
    if (book == null ||
        chapterIndex < 0 ||
        chapterIndex >= chapterStore.chapters.length) {
      return;
    }
    final chapter = chapterStore.chapters[chapterIndex];
    mediaSession?.updateChapter(
      bookId: book.id,
      chapterId: chapter.id,
      bookTitle: book.title,
      chapterTitle: chapter.title,
      author: book.author,
      hasPreviousChapter: chapterIndex > 0,
      hasNextChapter: chapterIndex < chapterStore.chapters.length - 1,
    );
  }

  void _attachToChapter() {
    syncMediaSessionChapter();
    ttsService.onHighlightChanged = _handleHighlight;
    ttsService.onContentCompleted = _handleChapterCompleted;
  }

  void _handleHighlight(TtsHighlight? highlight) {
    if (!isMounted()) return;
    controller.setTtsHighlight(highlight);
    // 翻页模式由 PagedReader 自己翻到高亮那页。
    if (highlight == null ||
        chapterStore.isPdf ||
        controller.readingMode != ReadingMode.scroll) {
      return;
    }
    onRevealScrollHighlight(
      controller.currentChapterIndex,
      highlight.focusStart,
      highlight.focusEnd,
    );
  }

  Future<void> _handleChapterCompleted() async {
    if (!isMounted() ||
        _chapterTransitionInProgress ||
        chapterStore.chapters.isEmpty) {
      return;
    }
    final completedIndex = controller.currentChapterIndex;
    if (completedIndex >= chapterStore.chapters.length - 1) {
      ttsService.cancelSleepTimer();
      controller.setTtsHighlight(null);
      return;
    }

    await playChapter(
      completedIndex + 1,
      expectedCurrentIndex: completedIndex,
    );
  }

  Future<void> playPreviousChapter() =>
      playChapter(controller.currentChapterIndex - 1);

  Future<void> playNextChapter() =>
      playChapter(controller.currentChapterIndex + 1);

  Future<void> playChapter(
    int targetIndex, {
    int? expectedCurrentIndex,
    int? startOffset,
  }) async {
    if (!isMounted() ||
        targetIndex < 0 ||
        targetIndex >= chapterStore.chapters.length ||
        (expectedCurrentIndex != null &&
            controller.currentChapterIndex != expectedCurrentIndex)) {
      return;
    }
    final transitionRevision = ++_chapterTransitionRevision;
    _chapterTransitionInProgress = true;
    try {
      if (expectedCurrentIndex == null &&
          (ttsService.isPlaying || ttsService.isPaused)) {
        await ttsService.stop(cancelSleepTimer: false);
      }
      await onSaveProgress();
      if (!isMounted() ||
          transitionRevision != _chapterTransitionRevision ||
          (expectedCurrentIndex != null &&
              expectedCurrentIndex != controller.currentChapterIndex)) {
        return;
      }

      onSwitchToChapter(targetIndex);

      if (chapterStore.isPdf) {
        final loaded = await chapterStore.loadPdfPageContent(targetIndex);
        if (loaded && isMounted()) onContentUpdated();
        onPdfJumpToPage(targetIndex);
      } else if (chapterStore.rawContentAt(targetIndex).isEmpty) {
        final loaded = await chapterStore.ensureChapterLoaded(targetIndex);
        if (!isMounted() || transitionRevision != _chapterTransitionRevision) {
          return;
        }
        if (loaded.isNotEmpty) {
          onContentUpdated();
        }
      }

      final content = _readableTextAt(targetIndex);
      if (content.trim().isEmpty) {
        ttsService.cancelSleepTimer();
        if (isMounted()) {
          onMessage('目标章节没有可朗读的文字，连续朗读已停止。');
        }
        return;
      }

      _attachToChapter();
      final normalizedStartOffset =
          startOffset?.clamp(0, content.length).toInt();
      if (normalizedStartOffset != null) {
        final targetPosition =
            content.isEmpty ? 0.0 : normalizedStartOffset / content.length;
        onRestoreChapterPosition(targetIndex, targetPosition);
      }
      await waitEndOfFrame();
      if (!isMounted() ||
          transitionRevision != _chapterTransitionRevision ||
          targetIndex != controller.currentChapterIndex) {
        return;
      }
      await prepareForPlayback();
      if (!isMounted() || transitionRevision != _chapterTransitionRevision) {
        return;
      }
      final started = normalizedStartOffset == null
          ? await ttsService.play(content)
          : await ttsService.playFromOffset(content, normalizedStartOffset);
      if (!started && isMounted()) {
        onMessage(
          ttsService.lastError ?? '无法继续朗读目标章节。',
          duration: const Duration(seconds: 5),
        );
      }
    } finally {
      if (transitionRevision == _chapterTransitionRevision) {
        _chapterTransitionInProgress = false;
      }
    }
  }

  void stopForManualNavigation() {
    _chapterTransitionRevision++;
    if (ttsService.isPlaying ||
        ttsService.isPaused ||
        _chapterTransitionInProgress) {
      unawaited(ttsService.stop());
    }
    _chapterTransitionInProgress = false;
    controller.setTtsHighlight(null);
  }
}
