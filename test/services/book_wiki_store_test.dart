import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/models/book_wiki_entry.dart';
import 'package:yunchuang/providers/ai/agent_models.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/widgets/ai_chat/book_wiki_sheet.dart';

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('BookWikiStore 支持持久化、按同名合并更新及防剧透边界过滤', () async {
    var clock = DateTime.utc(2026, 12, 30, 10, 0);
    final store = BookWikiStore(prefs, now: () => clock);

    final entry1 = await store.upsertEntry(
      bookId: 1,
      name: '夏莉尔',
      category: BookWikiCategory.character,
      summary: '藏书塔的守护者。',
      aliases: const ['白发少女'],
      recordedChapterIndex: 2,
      recordedChapterTitle: '第三章 塔中相遇',
      sourceReferences: const [
        AiSourceReference(
          type: 'book_search',
          title: '第三章 塔中相遇',
          snippet: '夏莉尔合上古籍。',
          bookId: 1,
          chapterId: 30,
        ),
      ],
    );

    clock = clock.add(const Duration(minutes: 5));
    await store.upsertEntry(
      bookId: 1,
      name: '幕后黑手',
      category: BookWikiCategory.character,
      summary: '在第五十章揭晓真实身份。',
      recordedChapterIndex: 49,
      recordedChapterTitle: '第五十章 真相',
    );

    clock = clock.add(const Duration(minutes: 5));
    await store.upsertEntry(
      bookId: 1,
      name: '全书剧透设定',
      category: BookWikiCategory.lore,
      summary: '结局核心反转。',
      recordedChapterIndex: 0,
      createdUnderFullBook: true,
    );

    // 严格防剧透且读到第 5 章（index=4）时，仅展示夏莉尔，隐藏更后章节与全书模式词条
    final strictView = store.visibleEntriesForBook(
      1,
      spoilerLevel: SpoilerProtectionLevel.strict,
      currentChapterIndex: 4,
    );
    expect(strictView.visible.map((e) => e.name), ['夏莉尔']);
    expect(strictView.hiddenSpoilerCount, 2);

    // 允许全书模式下全部可见
    final fullView = store.visibleEntriesForBook(
      1,
      spoilerLevel: SpoilerProtectionLevel.fullBook,
      currentChapterIndex: 4,
    );
    expect(fullView.visible.length, 3);
    expect(fullView.hiddenSpoilerCount, 0);

    // 同名不区分大小写更新时复用 id，不重复建卡
    clock = clock.add(const Duration(minutes: 5));
    final updated = await store.upsertEntry(
      bookId: 1,
      name: '夏莉尔',
      category: BookWikiCategory.character,
      summary: '藏书塔的守护者，擅长封印术。',
      recordedChapterIndex: 4,
    );
    expect(updated.id, entry1.id);
    expect(store.entriesForBook(1).length, 3);
    expect(updated.sourceReferences.length, 1);

    // 删除词条
    await store.deleteEntry(1, entry1.id);
    expect(store.entriesForBook(1).length, 2);
  });

  test('同名无 id 归档绝不合并隐藏的剧透词条，且显式编辑不放宽防剧透边界', () async {
    var clock = DateTime.utc(2026, 12, 30, 12, 0);
    final store = BookWikiStore(prefs, now: () => clock);

    final spoilerEntry = await store.upsertEntry(
      bookId: 9,
      name: '守塔人',
      category: BookWikiCategory.character,
      summary: '第 50 章揭露的终极反派真相。',
      recordedChapterIndex: 49,
      recordedChapterTitle: '第五十章 真相',
      sourceReferences: const [
        AiSourceReference(
          type: 'chapter',
          title: '第五十章 真相',
          snippet: '终极反转剧透原文。',
          bookId: 9,
          chapterId: 500,
        ),
      ],
    );

    // 读者在第 3 章（strict）保存同名词条，应独立建卡且不得继承第 50 章出处
    clock = clock.add(const Duration(minutes: 1));
    final safeEntry = await store.upsertEntry(
      bookId: 9,
      name: '守塔人',
      category: BookWikiCategory.character,
      summary: '前期出场的温和老者。',
      recordedChapterIndex: 2,
      recordedChapterTitle: '第三章 初遇',
    );
    expect(safeEntry.id, isNot(spoilerEntry.id));
    expect(safeEntry.sourceReferences, isEmpty);
    expect(store.entriesForBook(9).length, 2);

    final strictAtCh3 = store.visibleEntriesForBook(
      9,
      spoilerLevel: SpoilerProtectionLevel.strict,
      currentChapterIndex: 2,
    );
    expect(strictAtCh3.visible.map((e) => e.id), [safeEntry.id]);
    expect(strictAtCh3.hiddenSpoilerCount, 1);

    // 显式编辑原剧透词条即使传入更早章节号，也不能把 recordedChapterIndex 降级
    clock = clock.add(const Duration(minutes: 1));
    final editedSpoiler = await store.upsertEntry(
      id: spoilerEntry.id,
      bookId: 9,
      name: '守塔人',
      category: BookWikiCategory.character,
      summary: '修正错别字后的第 50 章真相。',
      recordedChapterIndex: 1,
      recordedChapterTitle: '第二章',
    );
    expect(editedSpoiler.recordedChapterIndex, 49);
    expect(editedSpoiler.recordedChapterTitle, '第五十章 真相');
  });

  test('guessEntityNameFromQuestion 能从常见追问提取词条名称', () {
    expect(
      BookWikiStore.guessEntityNameFromQuestion('夏莉尔是谁？'),
      '夏莉尔',
    );
    expect(
      BookWikiStore.guessEntityNameFromQuestion('请问「藏书塔」是什么地方？'),
      '藏书塔',
    );
    expect(
      BookWikiStore.guessEntityNameFromQuestion(
        '介绍一下这个人',
        selectedText: '艾伦',
      ),
      '艾伦',
    );
  });

  test('buildSpoilerFreeRecapPrompt 在严格防剧透下包含已读边界要求', () {
    final prompt = BookWikiStore.buildSpoilerFreeRecapPrompt(
      spoilerLevel: SpoilerProtectionLevel.strict,
      currentChapterIndex: 9,
      currentChapterTitle: '第十章 启程',
    );
    expect(prompt, contains('前情提要'));
    expect(prompt, contains('第十章 启程'));
    expect(prompt, contains('已读边界'));
    expect(prompt, contains('剧情回顾'));
  });

  testWidgets('BookWikiSheet 支持防剧透隐藏提示、分类筛选与新建词条', (tester) async {
    final store = BookWikiStore(prefs);
    await store.upsertEntry(
      bookId: 7,
      name: '藏书塔',
      category: BookWikiCategory.location,
      summary: '高耸于城北的古老塔楼。',
      recordedChapterIndex: 1,
    );
    await store.upsertEntry(
      bookId: 7,
      name: '终章秘宝',
      category: BookWikiCategory.item,
      summary: '仅在后期出现。',
      recordedChapterIndex: 80,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showBookWikiSheet(
                  context,
                  bookId: 7,
                  bookTitle: '藏书塔',
                  spoilerLevel: SpoilerProtectionLevel.strict,
                  currentChapterIndex: 5,
                ),
                child: const Text('打开档案'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开档案'));
    await tester.pumpAndSettle();

    expect(find.text('人物与设定档案'), findsOneWidget);
    expect(find.text('藏书塔'), findsOneWidget);
    expect(find.text('终章秘宝'), findsNothing);
    expect(find.textContaining('已隐藏 1 条'), findsOneWidget);

    // 点击新建保存一个人物词条
    await tester.tap(find.byKey(const Key('wiki-add-entry-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('wiki-editor-name')), '管理员');
    await tester.enterText(
      find.byKey(const Key('wiki-editor-summary')),
      '负责整理典籍的神秘人物。',
    );
    await tester.tap(find.byKey(const Key('wiki-editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('管理员'), findsOneWidget);
  });
}
