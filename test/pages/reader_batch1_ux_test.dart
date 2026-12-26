import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/models/reader_locator.dart';
import 'package:yunchuang/pages/reader/immersive_reader_shell.dart';
import 'package:yunchuang/pages/reader/paged_reader.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/pages/reader/reader_search_sheet.dart';
import 'package:yunchuang/pages/reader/reader_toc_sheet.dart';
import 'package:yunchuang/pages/reader/reader_toolbar.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/services/search_service.dart';

class _TestNoteDao {
  final List<Note> bookmarks;

  _TestNoteDao({this.bookmarks = const []});

  Future<List<Note>> bookmarksForBook(int bookId) async => bookmarks;
}

void main() {
  group('PagedReader tap-zone page turn', () {
    final longText = List.filled(1200, '分页阅读点击左右热区翻页与中区工具栏切换测试。').join();

    int currentPage(WidgetTester tester) {
      final indicator = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data ?? '')
          .firstWhere((text) => RegExp(r'^\d+ / \d+$').hasMatch(text));
      return int.parse(indicator.split('/').first.trim());
    }

    testWidgets('tapping right/left zones turns pages and center toggles bar',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = ReaderController(bookId: 1)
        ..chapterCount = 2
        ..setToolbarVisible(false);
      final pagedController = PagedReaderController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              onTapLeftZone: pagedController.turnPreviousPage,
              onTapRightZone: pagedController.turnNextPage,
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: '第一章',
                currentChapter: 0,
                totalChapters: 2,
              ),
              readerBody: PagedReader(
                controller: pagedController,
                content: longText,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(currentPage(tester), 1);
      expect(controller.toolbarVisible, isFalse);

      // 点右侧热区：翻到第 2 页，不弹出工具栏。
      await tester.tapAt(const Offset(360, 400));
      await tester.pumpAndSettle();
      expect(currentPage(tester), 2);
      expect(controller.toolbarVisible, isFalse);

      // 点左侧热区：回到第 1 页，不弹出工具栏。
      await tester.tapAt(const Offset(40, 400));
      await tester.pumpAndSettle();
      expect(currentPage(tester), 1);
      expect(controller.toolbarVisible, isFalse);

      // 点中间区域：呼出工具栏，不翻页。
      await tester.tapAt(const Offset(200, 400));
      await tester.pumpAndSettle();
      expect(currentPage(tester), 1);
      expect(controller.toolbarVisible, isTrue);

      // 工具栏可见时点右侧热区（避开最右 52px 的下一章边栏按钮）：先收起工具栏，不误翻页。
      await tester.tapAt(const Offset(320, 400));
      await tester.pumpAndSettle();
      expect(currentPage(tester), 1);
      expect(controller.toolbarVisible, isFalse);
    });

    test('tapToTurnPage preference persists across container reloads',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final c1 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      expect(c1.read(preferencesProvider).tapToTurnPage, isTrue);
      c1.read(preferencesProvider.notifier).updateTapToTurnPage(false);
      expect(c1.read(preferencesProvider).tapToTurnPage, isFalse);
      c1.dispose();

      final c2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      expect(c2.read(preferencesProvider).tapToTurnPage, isFalse);
      c2.dispose();
    });
  });

  group('In-book search', () {
    late AppDatabase db;
    late SearchService searchService;
    late int bookA;
    late int bookB;

    setUp(() async {
      db = AppDatabase.connect(NativeDatabase.memory());
      searchService = SearchService(db);
      bookA = await db.into(db.books).insert(
            BooksCompanion.insert(
              title: '红楼梦',
              filePath: '/tmp/hlm.txt',
              format: 'txt',
              fileSize: 100,
            ),
          );
      bookB = await db.into(db.books).insert(
            BooksCompanion.insert(
              title: '其他书',
              filePath: '/tmp/other.txt',
              format: 'txt',
              fileSize: 100,
            ),
          );

      for (final entry in [
        ChaptersCompanion.insert(
          bookId: bookA,
          title: '第一回',
          contentIndex: 0,
          sortOrder: 0,
          content: const Value('贾芸初见凤姐，还提到 phoenix 关键词。'),
        ),
        ChaptersCompanion.insert(
          bookId: bookA,
          title: '第二回',
          contentIndex: 1,
          sortOrder: 1,
          content: const Value('贾芸二次出场，在廊下候着。'),
        ),
        ChaptersCompanion.insert(
          bookId: bookA,
          title: '第三回',
          contentIndex: 2,
          sortOrder: 2,
          content: const Value('贾芸后续故事与 phoenix 结局。'),
        ),
        ChaptersCompanion.insert(
          bookId: bookB,
          title: '无关章节',
          contentIndex: 0,
          sortOrder: 0,
          content: const Value('另一本书也写到了贾芸和 phoenix。'),
        ),
      ]) {
        await db.into(db.chapters).insert(entry);
      }
    });

    tearDown(() => db.close());

    test(
        'scopes CJK and ASCII queries to single book and respects maxSortOrder',
        () async {
      // 中文子串：仅搜 bookA，按阅读顺序排列，不串入 bookB。
      final allCjk = await searchService.searchInBook(bookA, '贾芸');
      expect(allCjk.map((r) => r.chapterTitle).toList(), ['第一回', '第二回', '第三回']);
      expect(allCjk.every((r) => r.bookId == bookA), isTrue);

      // 仅搜已读（sortOrder <= 1）：拦住第三回。
      final readOnlyCjk = await searchService.searchInBook(
        bookA,
        '贾芸',
        maxSortOrder: 1,
      );
      expect(
        readOnlyCjk.map((r) => r.chapterTitle).toList(),
        ['第一回', '第二回'],
      );

      // 英文 FTS5 路径同样隔离书目与已读边界。
      final readOnlyAscii = await searchService.searchInBook(
        bookA,
        'phoenix',
        maxSortOrder: 1,
      );
      expect(readOnlyAscii.map((r) => r.chapterTitle).toList(), ['第一回']);

      final allAscii = await searchService.searchInBook(bookA, 'phoenix');
      expect(allAscii.map((r) => r.chapterTitle).toList(), ['第一回', '第三回']);
    });

    testWidgets(
        'ReaderSearchSheet switches scope, strips HTML, returns locator',
        (tester) async {
      final chapters = [
        const Chapter(
          id: 10,
          bookId: 1,
          title: '第一章',
          contentIndex: 0,
          sortOrder: 0,
        ),
        const Chapter(
          id: 20,
          bookId: 1,
          title: '第二章',
          contentIndex: 1,
          sortOrder: 1,
        ),
      ];
      ReaderLocator? selected;
      final recordedScopes = <int?>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await ReaderSearchSheet.show(
                    context,
                    bookId: 1,
                    bookFormat: 'epub',
                    chapters: chapters,
                    currentChapterIndex: 0,
                    initialReadOnly: true,
                    onSearch: (query, {maxSortOrder}) async {
                      recordedScopes.add(maxSortOrder);
                      if (maxSortOrder != null) return const [];
                      return [
                        SearchResult(
                          type: 'chapter',
                          id: 20,
                          title: '第二章',
                          bookId: 1,
                          chapterId: 20,
                          bookTitle: '测试书',
                          chapterTitle: '第二章',
                          highlight: '<p>这是»关键«词的<b>片段</b></p>',
                          locator: ReaderLocator(
                            bookId: 1,
                            chapterId: 20,
                            query: query,
                          ),
                        ),
                      ];
                    },
                  );
                },
                child: const Text('打开搜索'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开搜索'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('reader-search-input')),
        '关键',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(recordedScopes, [0]);
      expect(
          find.byKey(const Key('reader-search-switch-full')), findsOneWidget);

      await tester.tap(find.byKey(const Key('reader-search-switch-full')));
      await tester.pumpAndSettle();

      expect(recordedScopes, [0, null]);
      expect(find.text('第 2 章'), findsOneWidget);
      // EPUB HTML 标签应已清理，不露出原始 <p>/<b>。
      expect(find.textContaining('<p>'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('reader-search-hit-0')));
      await tester.pumpAndSettle();

      expect(selected, isNotNull);
      expect(selected!.chapterId, 20);
      expect(selected!.query, '关键');
    });

    test(
        'ReaderSearchSheet.cleanSnippet strips truncated HTML fragments while preserving decoded entities',
        () {
      expect(
        ReaderSearchSheet.cleanSnippet(
          '…lass="body">»关键«词 &gt; 测试<span class="fn',
          stripHtml: true,
        ),
        '关键词 > 测试',
      );
      expect(
        ReaderSearchSheet.cleanSnippet(
          '<p>a &lt; b &amp; &quot;c&quot;</p>',
          stripHtml: true,
        ),
        'a < b & "c"',
      );
      expect(
        ReaderSearchSheet.cleanSnippet(
          'plain > text < here',
          stripHtml: false,
        ),
        'plain > text < here',
      );
    });
  });

  group('ReaderTocSheet enhancements', () {
    final chapters = [
      const Chapter(
        id: 1,
        bookId: 7,
        title: '序幕：风起',
        contentIndex: 0,
        sortOrder: 0,
      ),
      const Chapter(
        id: 2,
        bookId: 7,
        title: '第一章 青萍之末',
        contentIndex: 1,
        sortOrder: 1,
      ),
      const Chapter(
        id: 3,
        bookId: 7,
        title: '第二章 尾声',
        contentIndex: 2,
        sortOrder: 2,
      ),
    ];

    testWidgets(
        'supports chapter filter, reverse order, bookmark delete, notes tab',
        (tester) async {
      final now = DateTime.utc(2026, 6, 1, 10, 0);
      final bookmark = Note(
        id: 101,
        bookId: 7,
        chapterId: 2,
        selectedText: null,
        content: null,
        pageNumber: null,
        positionStart: 4200,
        positionEnd: null,
        createdAt: now,
        updatedAt: now,
        type: 'bookmark',
      );
      final highlight = Note(
        id: 202,
        bookId: 7,
        chapterId: 3,
        selectedText: '这是被划线的一句原文',
        content: null,
        pageNumber: null,
        positionStart: 10,
        positionEnd: 20,
        createdAt: now,
        updatedAt: now,
        type: 'highlight',
      );

      final controller = ReaderController(bookId: 7)
        ..chapterCount = chapters.length
        ..setCurrentChapterIndex(0);
      addTearDown(controller.dispose);

      int? selectedChapter;
      final deletedBookmarks = <int>[];
      Note? selectedNote;
      final deletedNotes = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => ReaderTocSheet.show(
                  context,
                  chapters: chapters,
                  controller: controller,
                  noteDao: _TestNoteDao(bookmarks: [bookmark]),
                  onChapterSelected: (idx) => selectedChapter = idx,
                  onBookmarkSelected: (_, __) {},
                  onBookmarkDeleted: (id) async => deletedBookmarks.add(id),
                  loadNotes: () async => [highlight],
                  onNoteSelected: (note) => selectedNote = note,
                  onNoteDeleted: (note) async => deletedNotes.add(note.id),
                ),
                child: const Text('打开目录'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开目录'));
      await tester.pumpAndSettle();

      // 1. 倒序切换：最后一章排到最前面。
      await tester.tap(find.byKey(const Key('toc-sort-toggle')));
      await tester.pumpAndSettle();
      final lastChapterTop =
          tester.getTopLeft(find.byKey(const ValueKey('toc-chapter-2'))).dy;
      final firstChapterTop =
          tester.getTopLeft(find.byKey(const ValueKey('toc-chapter-0'))).dy;
      expect(lastChapterTop, lessThan(firstChapterTop));

      // 2. 关键词筛选：只保留匹配章节，隐藏进度滑杆。
      await tester.enterText(find.byKey(const Key('toc-filter-input')), '青萍');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('toc-chapter-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('toc-chapter-0')), findsNothing);
      expect(find.byKey(const Key('toc-global-progress')), findsNothing);

      // 3. 切到书签页并删除书签。
      await tester.tap(find.widgetWithText(Tab, '书签'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('toc-delete-bookmark-101')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('toc-delete-bookmark-101')));
      await tester.pumpAndSettle();
      expect(deletedBookmarks, [101]);
      expect(find.text('还没有书签'), findsOneWidget);

      // 4. 切到笔记页并点击跳转。
      await tester.tap(find.widgetWithText(Tab, '笔记'));
      await tester.pumpAndSettle();
      expect(find.text('这是被划线的一句原文'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('toc-note-202')));
      await tester.pumpAndSettle();
      expect(selectedNote?.id, 202);

      // 再次打开验证目录点击与笔记删除。
      await tester.tap(find.text('打开目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toc-chapter-2')));
      await tester.pumpAndSettle();
      expect(selectedChapter, 2);

      await tester.tap(find.text('打开目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, '笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toc-delete-note-202')));
      await tester.pumpAndSettle();
      expect(deletedNotes, [202]);
      expect(find.text('本书还没有划线或笔记'), findsOneWidget);
    });
  });
}
