import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/pages/reader/reader_chapter_store.dart';
import 'package:yunchuang/pages/reader/reader_data_loader.dart';

class _FakeReaderDataSource implements ReaderDataSource {
  @override
  Future<ReaderData?> loadBook(int bookId, {int? targetChapterId}) async =>
      null;

  @override
  Future<Map<int, String>> loadPdfPageTexts(
    Book book,
    List<Chapter> chapters,
    Iterable<int> chapterIndexes, {
    Set<int>? ignoreIndexes,
  }) async =>
      const {};
}

void main() {
  test('EPUB readableTextAt caches stripped HTML and invalidates on update',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);

    final bookId = await db.into(db.books).insert(
          BooksCompanion.insert(
            title: 'EPUB 缓存测试',
            filePath: 'memory://cache.epub',
            format: 'epub',
            fileSize: 10,
          ),
        );
    final chapterId = await db.into(db.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: '第一章',
            contentIndex: 0,
            sortOrder: 0,
            content: const Value('<p>第一句。<b>加粗</b></p>'),
          ),
        );
    final book = await (db.select(db.books)
          ..where((row) => row.id.equals(bookId)))
        .getSingle();
    final chapters = await (db.select(db.chapters)
          ..where((row) => row.bookId.equals(bookId)))
        .get();

    final store = ReaderChapterStore(
      bookId: bookId,
      bookDao: BookDao(db),
      dataLoader: _FakeReaderDataSource(),
    );
    store.initialize(
      ReaderData(
        book: book,
        chapters: chapters,
        chapterContents: ['<p>第一句。<b>加粗</b></p>'],
        initialChapterIndex: 0,
      ),
    );

    final first = store.readableTextAt(0);
    final second = store.readableTextAt(0);
    expect(first, '第一句。加粗');
    expect(identical(first, second), isTrue);

    store.setChapterContent(0, '<p>更新后的内容</p>');
    expect(store.readableTextAt(0), '更新后的内容');
    expect(chapterId, greaterThan(0));
  });

  test('trimMemory frees distant chapters and preloadAdjacent reloads them',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);

    final bookId = await db.into(db.books).insert(
          BooksCompanion.insert(
            title: '分章缓存测试',
            filePath: 'memory://chapters.txt',
            format: 'txt',
            fileSize: 100,
          ),
        );
    for (var i = 0; i < 4; i++) {
      await db.into(db.chapters).insert(
            ChaptersCompanion.insert(
              bookId: bookId,
              title: '第${i + 1}章',
              contentIndex: i,
              sortOrder: i,
              content: Value(i == 2 ? '' : '第${i + 1}章正文'),
            ),
          );
    }
    final book = await (db.select(db.books)
          ..where((row) => row.id.equals(bookId)))
        .getSingle();
    final chapters = await (db.select(db.chapters)
          ..where((row) => row.bookId.equals(bookId)))
        .get();

    final store = ReaderChapterStore(
      bookId: bookId,
      bookDao: BookDao(db),
      dataLoader: _FakeReaderDataSource(),
    );
    store.initialize(
      ReaderData(
        book: book,
        chapters: chapters,
        chapterContents: ['第1章正文', '第2章正文', '', '第4章正文'],
        initialChapterIndex: 0,
      ),
    );

    store.trimMemory(0);
    expect(store.rawContentAt(0), '第1章正文');
    expect(store.rawContentAt(1), '第2章正文');
    expect(store.rawContentAt(3), isEmpty);

    var currentNotified = 0;
    await store.preloadAdjacent(
      2,
      isCurrentChapter: () => true,
      onCurrentChapterLoaded: () => currentNotified++,
    );
    expect(currentNotified, 1);
    expect(store.emptyChapterIndexes, contains(2));
    expect(store.rawContentAt(3), '第4章正文');
  });

  test('resolveSelectionOffset aligns exact and drifted offsets', () {
    const content = '甲乙丙丁，甲乙戊己，甲乙庚辛。';
    expect(ReaderChapterStore.resolveSelectionOffset(content, '甲乙', 5), 5);
    expect(ReaderChapterStore.resolveSelectionOffset(content, '甲乙', 9), 10);
    expect(ReaderChapterStore.resolveSelectionOffset(content, '不存在', 4), 4);
  });
}
