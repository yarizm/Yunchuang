import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/ai_dao.dart';
import 'package:yunchuang/providers/ai/agent_models.dart';
import 'package:yunchuang/providers/ai/ai_agent_service.dart';
import 'package:yunchuang/providers/ai/ai_provider.dart';
import 'package:yunchuang/providers/ai/ai_service.dart';
import 'package:yunchuang/providers/ai/ollama_provider.dart';
import 'package:yunchuang/providers/ai/openai_provider.dart';

class _MockDio extends Mock implements Dio {}

class _StaticAIService extends AIService {
  final AIProvider provider;

  _StaticAIService(AppDatabase db, this.provider) : super(AiDao(db));

  @override
  Future<AIProvider?> getDefaultProvider() async => provider;
}

Response<dynamic> _okResponse(Object data) => Response<dynamic>(
      data: data,
      statusCode: 200,
      requestOptions: RequestOptions(path: ''),
    );

DioException _httpError(int status, {Object? data}) => DioException(
      requestOptions: RequestOptions(path: ''),
      response: Response(
        statusCode: status,
        data: data,
        requestOptions: RequestOptions(path: ''),
      ),
      type: DioExceptionType.badResponse,
    );

Future<int> _seedBook(AppDatabase db) async {
  final bookId = await db.into(db.books).insert(
        BooksCompanion.insert(
          title: '红楼测试',
          filePath: 'memory://hlm.txt',
          format: 'txt',
          fileSize: 100,
        ),
      );
  await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第一回',
          content: const Value('贾芸为人精明能干，去荣国府求差事。'),
          contentIndex: 0,
          sortOrder: 0,
        ),
      );
  return bookId;
}

void main() {
  late _MockDio dio;
  late AppDatabase db;

  setUpAll(() {
    registerFallbackValue(Options());
  });

  setUp(() {
    dio = _MockDio();
    db = AppDatabase.connect(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('OpenAIProvider 通过原生 tools 协议调用本地搜索并返回答案', () async {
    final bookId = await _seedBook(db);
    final capturedRequests = <Map<String, dynamic>>[];

    when(
      () => dio.post<dynamic>(
        '/chat/completions',
        data: any(named: 'data'),
        options: any(named: 'options'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenAnswer((invocation) async {
      final payload =
          Map<String, dynamic>.from(invocation.namedArguments[#data] as Map);
      capturedRequests.add(payload);

      if (capturedRequests.length == 1) {
        return _okResponse({
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_1',
                    'type': 'function',
                    'function': {
                      'name': 'search_current_book',
                      'arguments': jsonEncode({'query': '贾芸', 'scope': 'full'}),
                    },
                  },
                ],
              },
            },
          ],
          'usage': {'prompt_tokens': 100, 'completion_tokens': 20},
        });
      }
      return _okResponse({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': '贾芸在第一回中去荣国府求差事，为人精明能干。',
            },
          },
        ],
        'usage': {'prompt_tokens': 150, 'completion_tokens': 30},
      });
    });

    final provider = OpenAIProvider(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test',
      model: 'gpt-4o-mini',
      dio: dio,
    );
    final agent = AIAgentService(
      aiService: _StaticAIService(db, provider),
      database: db,
    );

    final events = await agent
        .send(
          const AiPromptDraft(instruction: '贾芸做了什么？'),
          context: AgentContext(
            bookId: bookId,
            bookTitle: '红楼测试',
            spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
          ),
        )
        .toList();

    expect(capturedRequests, hasLength(2));
    expect(capturedRequests.first['tools'], isA<List>());
    expect(capturedRequests.first['tool_choice'], 'auto');

    final secondMessages = capturedRequests[1]['messages'] as List;
    expect(
      secondMessages.any(
        (m) =>
            m is Map &&
            m['role'] == 'tool' &&
            m['tool_call_id'] == 'call_1' &&
            (m['content'] as String).contains('贾芸'),
      ),
      isTrue,
    );

    expect(events.last.type, AgentEventType.done);
    expect(events.last.content, contains('荣国府'));
  });

  test('OllamaProvider 通过原生 /api/chat tools 协议执行工具并单轮直接回答', () async {
    final bookId = await _seedBook(db);
    final capturedRequests = <Map<String, dynamic>>[];

    when(
      () => dio.post<dynamic>(
        '/api/chat',
        data: any(named: 'data'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenAnswer((invocation) async {
      final payload =
          Map<String, dynamic>.from(invocation.namedArguments[#data] as Map);
      capturedRequests.add(payload);

      if (capturedRequests.length == 1) {
        return _okResponse({
          'message': {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'function': {
                  'name': 'search_current_book',
                  'arguments': {'query': '贾芸', 'scope': 'full'},
                },
              },
            ],
          },
          'prompt_eval_count': 80,
          'eval_count': 15,
        });
      }
      return _okResponse({
        'message': {
          'role': 'assistant',
          'content': '根据第一回，贾芸精明能干并去荣国府求差事。',
        },
        'prompt_eval_count': 120,
        'eval_count': 25,
      });
    });

    final provider = OllamaProvider(
      baseUrl: 'http://localhost:11434',
      model: 'qwen2.5:7b',
      dio: dio,
    );
    final agent = AIAgentService(
      aiService: _StaticAIService(db, provider),
      database: db,
    );

    final events = await agent
        .send(
          const AiPromptDraft(instruction: '介绍一下贾芸'),
          context: AgentContext(
            bookId: bookId,
            bookTitle: '红楼测试',
            spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
          ),
        )
        .toList();

    expect(capturedRequests, hasLength(2));
    expect(capturedRequests.first['tools'], isA<List>());
    final secondMessages = capturedRequests[1]['messages'] as List;
    expect(
      secondMessages.any(
        (m) =>
            m is Map &&
            m['role'] == 'tool' &&
            m['tool_name'] == 'search_current_book',
      ),
      isTrue,
    );
    expect(events.last.type, AgentEventType.done);
    expect(events.last.content, contains('贾芸'));
  });

  test('模型或网关不支持原生 tools（返回 400）时自动降级回 JSON Prompt 协议', () async {
    final bookId = await _seedBook(db);
    var calls = 0;

    when(
      () => dio.post<dynamic>(
        '/chat/completions',
        data: any(named: 'data'),
        options: any(named: 'options'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenAnswer((invocation) async {
      calls++;
      final payload = invocation.namedArguments[#data] as Map;
      if (payload.containsKey('tools')) {
        throw _httpError(400);
      }
      if (payload['stream'] == true) {
        throw _httpError(400);
      }
      if (calls == 2) {
        return _okResponse({
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': jsonEncode({
                  'action': 'final',
                  'answer': '已回退至 JSON 规划协议完成回答。',
                }),
              },
            },
          ],
        });
      }
      return _okResponse({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': '已回退至 JSON 规划协议完成回答。',
            },
          },
        ],
      });
    });

    final provider = OpenAIProvider(
      baseUrl: 'https://legacy.example.com/v1',
      apiKey: 'sk-legacy',
      model: 'legacy-model',
      dio: dio,
    );
    final agent = AIAgentService(
      aiService: _StaticAIService(db, provider),
      database: db,
    );

    final events = await agent
        .send(
          const AiPromptDraft(instruction: '简单总结'),
          context: AgentContext(
            bookId: bookId,
            bookTitle: '红楼测试',
            spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
          ),
        )
        .toList();

    expect(provider.supportsNativeTools, isFalse);
    expect(events.last.type, AgentEventType.done);
    expect(events.last.content, contains('JSON 规划协议'));
  });

  test('404 模型不存在与 400 上下文超限不会误判降级，也不会锁死原生 tools', () async {
    final bookId = await _seedBook(db);

    var requestCount = 0;
    when(
      () => dio.post<dynamic>(
        '/chat/completions',
        data: any(named: 'data'),
        options: any(named: 'options'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenAnswer((_) async {
      requestCount++;
      if (requestCount == 1) {
        throw _httpError(
          404,
          data: {
            'error': {'code': 'model_not_found', 'message': 'Model not found'},
          },
        );
      }
      throw _httpError(
        400,
        data: {
          'error': {
            'code': 'context_length_exceeded',
            'message': 'This model maximum context length is 8192 tokens',
          },
        },
      );
    });

    final provider = OpenAIProvider(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test',
      model: 'gpt-4o-mini',
      dio: dio,
    );
    final agent = AIAgentService(
      aiService: _StaticAIService(db, provider),
      database: db,
    );

    await expectLater(
      agent
          .send(
            const AiPromptDraft(instruction: '测试 404'),
            context: AgentContext(
              bookId: bookId,
              bookTitle: '红楼测试',
              spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
            ),
          )
          .toList(),
      throwsA(isA<DioException>()),
    );
    expect(requestCount, 1);
    expect(provider.supportsNativeTools, isTrue);

    await expectLater(
      agent
          .send(
            const AiPromptDraft(instruction: '测试 400 超长上下文'),
            context: AgentContext(
              bookId: bookId,
              bookTitle: '红楼测试',
              spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
            ),
          )
          .toList(),
      throwsA(isA<DioException>()),
    );
    expect(requestCount, 2);
    expect(provider.supportsNativeTools, isTrue);
  });

  test('原生工具调用达到 maxToolCalls 上限时发出状态提示并流式收尾', () async {
    final bookId = await _seedBook(db);
    var toolTurn = 0;

    when(
      () => dio.post<dynamic>(
        '/chat/completions',
        data: any(named: 'data'),
        options: any(named: 'options'),
        cancelToken: any(named: 'cancelToken'),
      ),
    ).thenAnswer((invocation) async {
      final payload = invocation.namedArguments[#data] as Map;
      if (payload.containsKey('tools')) {
        toolTurn++;
        return _okResponse({
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_$toolTurn',
                    'type': 'function',
                    'function': {
                      'name': 'search_current_book',
                      'arguments': jsonEncode(
                          {'query': '关键词$toolTurn', 'scope': 'full'}),
                    },
                  },
                ],
              },
            },
          ],
        });
      }
      if (payload['stream'] == true) {
        throw _httpError(500);
      }
      return _okResponse({
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': '已汇总前三次检索结果并作答。',
            },
          },
        ],
      });
    });

    final provider = OpenAIProvider(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test',
      model: 'gpt-4o-mini',
      dio: dio,
    );
    final agent = AIAgentService(
      aiService: _StaticAIService(db, provider),
      database: db,
    );

    final events = await agent
        .send(
          const AiPromptDraft(instruction: '反复检索'),
          context: AgentContext(
            bookId: bookId,
            bookTitle: '红楼测试',
            spoilerProtectionLevel: SpoilerProtectionLevel.fullBook,
          ),
        )
        .toList();

    expect(toolTurn, AIAgentService.maxToolCalls);
    expect(
      events.any(
        (e) =>
            e.type == AgentEventType.status &&
            e.content.contains('已达到 ${AIAgentService.maxToolCalls} 次上限'),
      ),
      isTrue,
    );
    expect(events.last.type, AgentEventType.done);
    expect(events.last.content, contains('已汇总'));
  });
}
