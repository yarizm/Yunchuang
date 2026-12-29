import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/services/silverbullet_service.dart';

typedef _StubHandler = ResponseBody Function(RequestOptions options);

class _StubAdapter implements HttpClientAdapter {
  final _StubHandler handler;
  final List<RequestOptions> requests = [];

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('SilverBulletConfig', () {
    test('规范化站点地址并正确编码中文路径', () {
      const config = SilverBulletConfig(
        baseUrl: ' notes.example.com/.fs/ ',
        token: 'secret-token',
      );
      expect(config.isComplete, isTrue);
      expect(config.normalizedBaseUrl, 'https://notes.example.com');
      expect(config.fsIndexUrl, 'https://notes.example.com/.fs');
      expect(
        config.fileUrl('夏莉尔番外/01 第一章 两个影子.md'),
        'https://notes.example.com/.fs/'
        '${Uri.encodeComponent('夏莉尔番外')}/'
        '${Uri.encodeComponent('01 第一章 两个影子.md')}',
      );
    });

    test('保留显式 http 协议', () {
      const config = SilverBulletConfig(
        baseUrl: 'http://127.0.0.1:3000/',
        token: 'tok',
      );
      expect(config.normalizedBaseUrl, 'http://127.0.0.1:3000');
    });
  });

  group('groupSilverBulletBooks & 自然排序', () {
    test('忽略系统目录与根目录文件，按目录分组并自然排序章节', () {
      final books = SilverBulletService.groupSilverBulletBooks(const [
        SilverBulletFileEntry(name: 'index.md', lastModified: 1, size: 10),
        SilverBulletFileEntry(
          name: '藏书塔与管理者的故事.md',
          lastModified: 1,
          size: 500,
        ),
        SilverBulletFileEntry(
          name: 'Library/Std/Config.md',
          lastModified: 1,
          size: 100,
        ),
        SilverBulletFileEntry(
          name: 'Repositories/Std.md',
          lastModified: 1,
          size: 100,
        ),
        SilverBulletFileEntry(
          name: '.hidden/01.md',
          lastModified: 1,
          size: 100,
        ),
        SilverBulletFileEntry(
          name: '夏莉尔番外/10 第十章 下雪以前.md',
          lastModified: 300,
          size: 1800,
        ),
        SilverBulletFileEntry(
          name: '夏莉尔番外/2 第二章 六个铜子.md',
          lastModified: 200,
          size: 1200,
        ),
        SilverBulletFileEntry(
          name: '夏莉尔番外/1 第一章 两个影子.md',
          lastModified: 100,
          size: 1500,
        ),
        SilverBulletFileEntry(
          name: '夏莉尔番外/cover.png',
          lastModified: 100,
          size: 900,
        ),
      ]);

      expect(books, hasLength(1));
      expect(books.single.title, '夏莉尔番外');
      expect(
        books.single.chapters.map((c) => c.name).toList(),
        [
          '夏莉尔番外/1 第一章 两个影子.md',
          '夏莉尔番外/2 第二章 六个铜子.md',
          '夏莉尔番外/10 第十章 下雪以前.md',
        ],
      );
    });
  });

  group('parseSilverBulletMarkdownChapter', () {
    test('提取一级标题并清理场景分隔线与行内标记', () {
      const raw = '\uFEFF---\ntags: novel\n---\n\n'
          '# 第一章  两个影子\n\n'
          '上个礼拜，**旧石渠**出了怪事。\n\n'
          '*  *  *\n\n'
          '参见 [[藏书塔与管理者的故事/01 第一章 长桌|长桌]] 与 [注释](https://example.com)。\n';

      final chapter = parseSilverBulletMarkdownChapter(
        raw,
        remotePath: '夏莉尔番外/01 第一章 两个影子.md',
        sortOrder: 0,
      );

      expect(chapter.title, '第一章 两个影子');
      expect(chapter.content.startsWith('上个礼拜，旧石渠出了怪事。'), isTrue);
      expect(chapter.content, contains('\n***\n'));
      expect(chapter.content, contains('参见 长桌 与 注释。'));
      expect(chapter.content, isNot(contains('# 第一章')));
    });

    test('缺少一级标题时从文件名去除序号前缀作为章名', () {
      final chapter = parseSilverBulletMarkdownChapter(
        '正文第一段。',
        remotePath: '新书/03 第三章 看家.md',
        sortOrder: 2,
      );

      expect(chapter.title, '第三章 看家');
      expect(chapter.content, '正文第一段。');
      expect(chapter.sortOrder, 2);
    });
  });

  group('SilverBulletService HTTP 请求与错误处理', () {
    const config = SilverBulletConfig(
      baseUrl: 'https://notes.example.com',
      token: 'tok-123',
    );

    test('附带 Bearer Token 与 X-Sync-Mode 头拉取书目与章节', () async {
      final adapter = _StubAdapter((options) {
        if (options.uri.path == '/.fs') {
          return ResponseBody.fromString(
            jsonEncode([
              {
                'name': '小说甲/01 第一章 开篇.md',
                'lastModified': 1700000000000,
                'size': 42,
                'contentType': 'text/markdown',
              },
            ]),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json'],
            },
          );
        }
        return ResponseBody.fromString(
          '# 第一章 开篇\n\n正文内容。',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/markdown; charset=utf-8'],
          },
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;
      final service = SilverBulletService(dio);

      final books = await service.listRemoteBooks(config);
      expect(books, hasLength(1));
      expect(books.single.title, '小说甲');

      final content =
          await service.readFile(config, books.single.chapters.single.name);
      expect(content, contains('正文内容。'));

      expect(
        adapter.requests.first.headers['Authorization'],
        'Bearer tok-123',
      );
      expect(adapter.requests.first.headers['X-Sync-Mode'], 'true');
    });

    test('重定向到 /.auth 或返回 HTML 登录页时给出明确认证错误', () async {
      final redirectDio = Dio()
        ..httpClientAdapter = _StubAdapter(
          (_) => ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['/.auth'],
            },
          ),
        );
      final service1 = SilverBulletService(redirectDio);
      await expectLater(
        () => service1.listRemoteBooks(config),
        throwsA(
          isA<SilverBulletException>().having(
            (e) => e.message,
            'message',
            contains('认证失败'),
          ),
        ),
      );

      final htmlDio = Dio()
        ..httpClientAdapter = _StubAdapter(
          (_) => ResponseBody.fromString(
            '<!DOCTYPE html><html><title>Login</title></html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );
      final service2 = SilverBulletService(htmlDio);
      await expectLater(
        () => service2.listRemoteBooks(config),
        throwsA(
          isA<SilverBulletException>().having(
            (e) => e.message,
            'message',
            contains('登录页'),
          ),
        ),
      );
    });
  });
}
