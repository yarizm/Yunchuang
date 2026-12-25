import 'dart:typed_data';

import '../../database/app_database.dart';
import '../../database/daos/book_dao.dart';
import '../../models/reader_locator.dart';
import '../../parsers/epub_parser.dart';
import '../../services/reader_passage_search.dart';
import 'read_passage_sheet.dart';
import 'reader_data_loader.dart';

/// 阅读页的章节正文、EPUB 富文本/插图与 PDF 页文本缓存，同时承载离线查前文检索。
///
/// 从 `_ReaderPageState` 拆出为纯 Dart 类，便于单测并避免每次 build 重复剥离 EPUB HTML。
class ReaderChapterStore {
  final int bookId;
  final BookDao bookDao;
  final ReaderDataSource dataLoader;

  Book? book;
  List<Chapter> chapters = const [];
  List<String> chapterContents = const [];
  final Set<int> loadedPdfTextPages = {};

  /// 已确认数据库里就是空串的章节，区分「还在加载」和「本章确无正文」。
  final Set<int> emptyChapterIndexes = {};

  Future<List<String?>>? _epubChapterFileNames;
  final Map<String, Future<Uint8List?>> _epubImageCache = {};
  final Map<int, ({String raw, String stripped})> _readableTextCache = {};

  ReaderChapterStore({
    required this.bookId,
    required this.bookDao,
    required this.dataLoader,
  });

  bool get isPdf => book?.format == 'pdf';
  bool get isEpub => book?.format == 'epub';

  void initialize(ReaderData data) {
    book = data.book;
    chapters = data.chapters;
    chapterContents = List.of(data.chapterContents);
    emptyChapterIndexes.clear();
    loadedPdfTextPages.clear();
    _epubChapterFileNames = null;
    _epubImageCache.clear();
    _readableTextCache.clear();
  }

  /// 当前章或任意章原始文本。越界时返回空串。
  String rawContentAt(int index) {
    if (index < 0 || index >= chapterContents.length) return '';
    return chapterContents[index];
  }

  /// 返回指定章节可供朗读/检索/定位的纯文本；EPUB 按章节缓存剥离结果，避免每次重建重复解析 HTML。
  String readableTextAt(int index) {
    if (index < 0 || index >= chapterContents.length) return '';
    final raw = chapterContents[index];
    if (!isEpub || raw.isEmpty) return raw;
    final cached = _readableTextCache[index];
    if (cached != null && identical(cached.raw, raw)) {
      return cached.stripped;
    }
    final stripped = EpubParser.stripHtml(raw);
    _readableTextCache[index] = (raw: raw, stripped: stripped);
    return stripped;
  }

  String readableText(String raw) {
    if (!isEpub || raw.isEmpty) return raw;
    return EpubParser.stripHtml(raw);
  }

  void setChapterContent(int index, String content) {
    if (index < 0 || index >= chapterContents.length) return;
    chapterContents[index] = content;
    _readableTextCache.remove(index);
    if (content.isEmpty) {
      emptyChapterIndexes.add(index);
    } else {
      emptyChapterIndexes.remove(index);
    }
  }

  /// 释放远离当前章的正文缓存，仅保留 `[centerIndex - 1, centerIndex + 1]`。
  void trimMemory(int centerIndex) {
    if (isPdf) return;
    for (var index = 0; index < chapterContents.length; index++) {
      if ((index - centerIndex).abs() > 1) {
        chapterContents[index] = '';
        _readableTextCache.remove(index);
      }
    }
  }

  /// 优先加载目标章并回调刷新 UI，再并行预热相邻章节。
  Future<void> preloadAdjacent(
    int centerIndex, {
    required bool Function() isCurrentChapter,
    required void Function() onCurrentChapterLoaded,
  }) async {
    final currentBook = book;
    if (currentBook == null ||
        centerIndex < 0 ||
        centerIndex >= chapters.length ||
        centerIndex >= chapterContents.length) {
      return;
    }

    if (currentBook.format == 'pdf') {
      final loaded = await dataLoader.loadPdfPageTexts(
        currentBook,
        chapters,
        [centerIndex - 1, centerIndex, centerIndex + 1],
        ignoreIndexes: loadedPdfTextPages,
      );
      if (loaded.isEmpty) return;
      for (final entry in loaded.entries) {
        if (entry.key >= 0 && entry.key < chapterContents.length) {
          chapterContents[entry.key] = entry.value;
          loadedPdfTextPages.add(entry.key);
        }
      }
      onCurrentChapterLoaded();
      return;
    }

    final indexes = [centerIndex, centerIndex - 1, centerIndex + 1]
        .where((index) => index >= 0 && index < chapters.length)
        .toList(growable: false);

    if (chapterContents[centerIndex].isEmpty) {
      final cached = await bookDao.getChapterContent(chapters[centerIndex].id);
      if (cached != null && centerIndex < chapterContents.length) {
        setChapterContent(centerIndex, cached);
        if (isCurrentChapter()) {
          onCurrentChapterLoaded();
        }
      }
    }

    await Future.wait([
      for (final index in indexes.skip(1))
        if (index < chapterContents.length && chapterContents[index].isEmpty)
          bookDao.getChapterContent(chapters[index].id).then((cached) {
            if (cached != null && index < chapterContents.length) {
              chapterContents[index] = cached;
              _readableTextCache.remove(index);
            }
          }),
    ]);
  }

  /// 加载指定 PDF 页及其相邻页的提取文本。返回值表示是否有新文本落入缓存。
  Future<bool> loadPdfPageContent(int chapterIndex) async {
    final currentBook = book;
    if (currentBook == null ||
        currentBook.format != 'pdf' ||
        chapterIndex < 0 ||
        chapterIndex >= chapters.length ||
        loadedPdfTextPages.contains(chapterIndex)) {
      return false;
    }
    final loaded = await dataLoader.loadPdfPageTexts(
      currentBook,
      chapters,
      [chapterIndex - 1, chapterIndex, chapterIndex + 1],
      ignoreIndexes: loadedPdfTextPages,
    );
    if (loaded.isEmpty) return false;
    for (final entry in loaded.entries) {
      chapterContents[entry.key] = entry.value;
      loadedPdfTextPages.add(entry.key);
    }
    return true;
  }

  /// 确保指定章节内容已加载到缓存中并返回原始文本。
  Future<String> ensureChapterLoaded(int chapterIndex) async {
    if (chapterIndex < 0 || chapterIndex >= chapters.length) return '';
    final existing = chapterContents[chapterIndex];
    if (existing.isNotEmpty) return existing;

    if (isPdf) {
      await loadPdfPageContent(chapterIndex);
      return chapterContents[chapterIndex];
    }

    final loaded = await bookDao.getChapterContent(chapters[chapterIndex].id);
    if (loaded == null) return '';
    if (loaded.isNotEmpty) {
      setChapterContent(chapterIndex, loaded);
    } else {
      emptyChapterIndexes.add(chapterIndex);
    }
    return loaded;
  }

  Future<List<String?>> loadEpubChapterFileNames() {
    final currentBook = book;
    if (currentBook == null || currentBook.format != 'epub') {
      return Future.value(const []);
    }
    return _epubChapterFileNames ??=
        EpubParser.readChapterFileNames(currentBook.filePath);
  }

  Future<Uint8List?> loadEpubImage(int chapterIndex, String imageSrc) {
    final currentBook = book;
    if (currentBook == null ||
        currentBook.format != 'epub' ||
        currentBook.filePath.isEmpty) {
      return Future.value(null);
    }
    final cacheKey = '$chapterIndex::$imageSrc';
    if (_epubImageCache.length >= 64 &&
        !_epubImageCache.containsKey(cacheKey)) {
      _epubImageCache.remove(_epubImageCache.keys.first);
    }
    return _epubImageCache.putIfAbsent(cacheKey, () async {
      try {
        final fileNames = await loadEpubChapterFileNames();
        final chapterFile = chapterIndex >= 0 && chapterIndex < fileNames.length
            ? fileNames[chapterIndex]
            : null;
        return await EpubParser.loadImageBytes(
          currentBook.filePath,
          chapterFileName: chapterFile,
          imageSrc: imageSrc,
        );
      } catch (_) {
        return null;
      }
    });
  }

  Stream<PassageChapter> passageChapters(List<Chapter> targetChapters) async* {
    final epub = isEpub;
    for (var i = 0; i < targetChapters.length; i += 24) {
      final end = (i + 24).clamp(i, targetChapters.length);
      final batch = targetChapters.sublist(i, end);
      final contents = await bookDao.getChapterContentBatch(
        bookId,
        batch.map((chapter) => chapter.id).toList(growable: false),
      );
      final rows = [
        for (final chapter in batch)
          if (contents[chapter.id] case final String text)
            (id: chapter.id, title: chapter.title, text: text),
      ];
      if (rows.length != batch.length) {
        throw StateError('Reader text missing for one or more chapters');
      }
      final texts = epub
          ? await EpubParser.stripHtmlBatch(rows.map((row) => row.text))
          : rows.map((row) => row.text).toList(growable: false);
      for (var j = 0; j < rows.length; j++) {
        yield (id: rows[j].id, title: rows[j].title, text: texts[j]);
      }
    }
  }

  Future<ReadPassageResult> searchReadPassages({
    required String term,
    required List<Chapter> targetChapters,
    required String selectedChapterText,
    required int readEnd,
  }) async {
    final lastChapter = targetChapters.last;
    final search = ReadPassageSearch(bookId: bookId, query: term);
    await for (final chapter in passageChapters(
      targetChapters.sublist(0, targetChapters.length - 1),
    )) {
      search.add(chapter);
    }
    search.add(
      (id: lastChapter.id, title: lastChapter.title, text: selectedChapterText),
      readEnd: readEnd,
    );

    final byId = {for (final chapter in targetChapters) chapter.id: chapter};
    final notes = <({Note note, Chapter chapter})>[];
    for (final note in await bookDao.notesOnChapters(bookId)) {
      final chapter = byId[note.chapterId];
      if (chapter == null || note.type == 'bookmark') continue;
      if (!search.matches(note.selectedText) && !search.matches(note.content)) {
        continue;
      }
      if (chapter.id == lastChapter.id) {
        final start = note.positionStart;
        final selected = note.selectedText;
        final end = note.positionEnd ??
            (start == null || selected == null
                ? null
                : start + selected.length);
        if (start == null ||
            end == null ||
            start < 0 ||
            end <= start ||
            end > readEnd) {
          continue;
        }
        if (selected != null &&
            selected.isNotEmpty &&
            selectedChapterText.substring(start, end).trim() !=
                selected.trim()) {
          continue;
        }
      }
      notes.add((note: note, chapter: chapter));
    }
    notes.sort((a, b) {
      final byChapter = b.chapter.sortOrder.compareTo(a.chapter.sortOrder);
      if (byChapter != 0) return byChapter;
      return (b.note.positionStart ?? -1).compareTo(a.note.positionStart ?? -1);
    });

    return (
      first: search.first,
      recent: search.recent,
      notes: [
        for (final entry in notes.take(5))
          (
            chapter: entry.chapter.title,
            excerpt: [
              if (entry.note.selectedText?.trim().isNotEmpty ?? false)
                entry.note.selectedText!.trim(),
              if (entry.note.content?.trim().isNotEmpty ?? false)
                entry.note.content!.trim(),
            ].join('\n'),
            locator: ReaderLocator(
              bookId: bookId,
              chapterId: entry.chapter.id,
              textOffsetStart: entry.note.positionStart,
              textOffsetEnd: entry.note.positionEnd,
              selectedText: entry.note.selectedText,
            ),
          ),
      ],
    );
  }

  /// 将选区起点校正到与 [selectedText] 最接近的准确字符偏移。
  static int resolveSelectionOffset(
    String content,
    String selectedText,
    int requestedOffset,
  ) {
    final offset = requestedOffset.clamp(0, content.length);
    if (selectedText.isEmpty) return offset;
    final end = offset + selectedText.length;
    if (end <= content.length &&
        content.substring(offset, end) == selectedText) {
      return offset;
    }

    var bestMatch = -1;
    var searchFrom = 0;
    while (searchFrom < content.length) {
      final match = content.indexOf(selectedText, searchFrom);
      if (match < 0) break;
      if (bestMatch < 0 ||
          (match - offset).abs() < (bestMatch - offset).abs()) {
        bestMatch = match;
      }
      searchFrom = match + selectedText.length;
    }
    return bestMatch >= 0 ? bestMatch : offset;
  }
}
