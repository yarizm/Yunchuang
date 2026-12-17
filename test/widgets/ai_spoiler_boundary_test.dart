import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/ai_dao.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/pages/reader/reader_overlays.dart';
import 'package:yunchuang/providers/ai/agent_models.dart';
import 'package:yunchuang/providers/ai/ai_provider.dart';
import 'package:yunchuang/providers/ai/ai_service.dart';
import 'package:yunchuang/providers/ai/character_persona_checkpoint.dart';
import 'package:yunchuang/providers/ai/character_persona_checkpoint_store.dart';
import 'package:yunchuang/providers/ai/spoiler_protection_provider.dart';
import 'package:yunchuang/providers/database_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';

const _readText = '已读：城门缓缓打开，旅人停下脚步。';
const _manualText = '亲自选中的句子。';
const _unreadMarker = '未读：银钥匙藏在屋檐下。';
const _chapterText = '$_readText$_manualText$_unreadMarker';

void main() {
  test('the reading cutoff handles start, end and a partial Unicode character',
      () {
    expect(AgentContext.readPrefix('首段', double.nan), isEmpty);
    expect(AgentContext.readPrefix('首段', 1), '首段');
    expect(AgentContext.readPrefix('甲🙂乙', 0.5), '甲');
    expect(
      const AgentContext(
        bookId: 1,
        currentChapterId: 1,
        surroundingText: _chapterText,
        currentPosition: 0.5,
      ).surroundingText,
      isNull,
      reason: 'Cannot bound a raw excerpt without its chapter coordinates.',
    );
  });

  testWidgets(
      'reader questions and strict chapter shortcuts send read text only',
      (tester) async {
    final fixture = await _Fixture.create();
    await fixture.open(tester);

    await fixture.ask(tester, '开头正在做什么？');
    expect(fixture.provider.allPayloads, contains(_readText));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));

    fixture.provider.clear();
    await tester.tap(find.text('总结已读部分'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads.single, contains('[本章已读内容]'));
    expect(fixture.provider.streamPayloads.single, contains(_readText));
    expect(fixture.provider.allPayloads, isNot(contains(_manualText)));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));

    final conversation = (await fixture.service.getConversations(
      bookId: fixture.book.id,
    ))
        .single;
    final messages = await fixture.service.getMessages(conversation.id);
    final draft = AiPromptDraft.attachmentsFromMetadata(
      messages.where((item) => item.role == 'user').last.metadataJson,
    );
    expect(draft.single.content, _readText);
  });

  testWidgets('a manual selection does not grant access to nearby unread text',
      (tester) async {
    final fixture = await _Fixture.create();
    await fixture.open(tester, selection: _manualText);

    expect(fixture.provider.plannerPayloads.single, contains('[选中文本]'));
    expect(fixture.provider.streamPayloads.single, contains(_manualText));
    expect(fixture.provider.allPayloads, contains(_readText));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));
  });

  testWidgets('ask shortcut can decline or allow this chapter only this turn',
      (tester) async {
    final fixture =
        await _Fixture.create(defaultLevel: SpoilerProtectionLevel.ask);
    await fixture.open(tester);

    await tester.tap(find.text('总结本章'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads, isEmpty);
    await tester.tap(find.text('仅使用已读内容'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads.single, contains('[本章已读内容]'));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));

    fixture.provider.clear();
    fixture.provider.answer = '获准后才知道：$_unreadMarker';
    await tester.tap(find.text('总结本章'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads, isEmpty);
    await tester.tap(find.text('本次允许'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads.single, contains('[本章内容]'));
    expect(fixture.provider.streamPayloads.single, contains(_unreadMarker));
    expect(
      fixture.provider.allPayloads,
      contains('"currentChapterUnreadAuthorized":true'),
    );
    expect(
      fixture.provider.allPayloads,
      isNot(contains('"unreadContentAuthorized":true')),
      reason:
          'Approving a shortcut must not authorize searching the full book.',
    );

    fixture.provider.clear();
    fixture.provider.answer = '只谈已读部分';
    await fixture.ask(tester, '下一条问题');
    expect(fixture.provider.allPayloads, contains(_readText));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));
  });

  testWidgets(
      'switching to strict and reopening do not replay privileged turns',
      (tester) async {
    final fixture =
        await _Fixture.create(defaultLevel: SpoilerProtectionLevel.fullBook);
    await fixture.open(tester);
    fixture.provider.answer = '全书档的旧回答：$_unreadMarker';
    await tester.tap(find.text('总结本章'));
    await _settleReader(tester);
    expect(fixture.provider.plannerPayloads.single, contains(_unreadMarker));

    await tester.tap(find.byTooltip('防剧透：允许全书'));
    await _settleReader(tester);
    // Strict is the sheet tile label, not the current effective tooltip.
    await tester.tap(find.text('严格防剧透').last);
    await _settleReader(tester);
    fixture.provider.clear();
    fixture.provider.answer = '本轮严格回复';
    await fixture.ask(tester, '切回严格以后');
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));
    expect(fixture.provider.allPayloads, contains(_readText));

    await tester.binding.handlePopRoute();
    await _settleReader(tester);
    await tester.tap(find.text('打开阅读助手'));
    await _settleReader(tester);
    expect(find.byTooltip('防剧透：严格防剧透'), findsOneWidget);

    fixture.provider.clear();
    await fixture.ask(tester, '打开历史会话后再问');
    expect(fixture.provider.allPayloads, contains('切回严格以后'));
    expect(fixture.provider.allPayloads, contains('本轮严格回复'));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));
  });

  testWidgets('legacy attachments and answer remain local in strict chat',
      (tester) async {
    final fixture = await _Fixture.create();
    final conversationId = await fixture.service.createConversation(
      '旧对话',
      bookId: fixture.book.id,
    );
    await fixture.service.appendMessage(
      conversationId,
      'user',
      '旧问题',
      metadataJson: await const AiPromptDraft(
        instruction: '旧问题',
        attachments: [
          AiAttachment(
              id: 'old-chapter', title: '本章内容', content: _unreadMarker),
        ],
      ).toPersistedMetadataJson(),
    );
    await fixture.service.appendMessage(
      conversationId,
      'assistant',
      '旧回答：$_unreadMarker',
    );

    await fixture.open(tester);
    expect(find.text('旧问题'), findsOneWidget);
    await fixture.ask(tester, '新问题');
    expect(fixture.provider.allPayloads, contains(_readText));
    expect(fixture.provider.allPayloads, isNot(contains(_unreadMarker)));
    expect(fixture.provider.allPayloads, isNot(contains('旧回答：')));
  });
}

Future<void> _settleReader(WidgetTester tester) async {
  // Drift loads conversations and checkpoints during the route animation.
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 10),
        ));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle(const Duration(milliseconds: 50));
}

class _Fixture {
  final AppDatabase database;
  final _CaptureProvider provider;
  final _LocalAIService service;
  final SharedPreferences preferences;
  final Book book;
  final Chapter chapter;

  _Fixture(this.database, this.provider, this.service, this.preferences,
      this.book, this.chapter);

  static Future<_Fixture> create({
    SpoilerProtectionLevel defaultLevel = SpoilerProtectionLevel.strict,
  }) async {
    final database = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(database.close);
    final provider = _CaptureProvider();
    final service = _LocalAIService(database, provider);
    SharedPreferences.setMockInitialValues({
      SpoilerProtectionNotifier.defaultLevelKey: defaultLevel.wireName,
    });
    final preferences = await SharedPreferences.getInstance();
    final book = await database.into(database.books).insertReturning(
          BooksCompanion.insert(
            title: '样书',
            filePath: 'sample.txt',
            format: 'txt',
            fileSize: 1,
          ),
        );
    final chapter = await database.into(database.chapters).insertReturning(
          ChaptersCompanion.insert(
            bookId: book.id,
            title: '第一章',
            content: const Value(_chapterText),
            contentIndex: 0,
            sortOrder: 0,
          ),
        );
    return _Fixture(database, provider, service, preferences, book, chapter);
  }

  Future<void> open(WidgetTester tester, {String? selection}) async {
    final controller = ReaderController(bookId: book.id)
      ..setScrollPosition((_readText.length + 0.5) / _chapterText.length);
    addTearDown(controller.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        aiServiceProvider.overrideWithValue(service),
        sharedPreferencesProvider.overrideWithValue(preferences),
        characterPersonaCheckpointStoreProvider.overrideWithValue(
          _NoopCheckpointStore(),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => ReaderOverlays.showAiPanel(
                context,
                bookId: book.id,
                book: book,
                chapter: chapter,
                controller: controller,
                chapterContent: _chapterText,
                selectedText: selection,
                spoilerProtectionLevel:
                    ref.read(spoilerProtectionProvider).levelFor(book.id),
              ),
              child: const Text('打开阅读助手'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开阅读助手'));
    await _settleReader(tester);
  }

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(find.byType(TextField), question);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _settleReader(tester);
  }
}

class _NoopCheckpointStore extends CharacterPersonaCheckpointStore {
  @override
  Future<CharacterPersonaGenerationCheckpoint?> loadForBook(
    int bookId, {
    DateTime? now,
  }) async =>
      null;
}

class _LocalAIService extends AIService {
  final AIProvider provider;

  _LocalAIService(AppDatabase database, this.provider) : super(AiDao(database));

  @override
  Future<AIProvider?> getDefaultProvider() async => provider;
}

class _CaptureProvider implements AIProvider {
  final plannerPayloads = <String>[];
  final streamPayloads = <String>[];
  String answer = '已根据正文完成。';

  String get allPayloads => [...plannerPayloads, ...streamPayloads].join('\n');

  void clear() {
    plannerPayloads.clear();
    streamPayloads.clear();
  }

  String _payload(String message, List<ChatMessage>? history) => [
        if (history != null) ...history.map((item) => item.content),
        message
      ].join('\n');

  @override
  String get name => '本地模拟 Provider';

  @override
  String get type => 'test';

  @override
  Future<String> chat(String message, {List<ChatMessage>? history}) async {
    plannerPayloads.add(_payload(message, history));
    return '{"action":"final"}';
  }

  @override
  Stream<String> chatStream(String message, {List<ChatMessage>? history}) {
    streamPayloads.add(_payload(message, history));
    return Stream.value(answer);
  }

  @override
  Future<String> complete(String prompt) async => '';

  @override
  Future<bool> testConnection() async => true;
}
