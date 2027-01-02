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
    test('规范化站点地址（小写主机、去默认端口与查询参数）并正确编码中文路径', () {
      const config = SilverBulletConfig(
        baseUrl: ' Notes.Example.COM:443/.fs/?foo=1#top ',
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

    test('保留显式 http 协议并拒绝非法地址', () {
      const local = SilverBulletConfig(
        baseUrl: 'http://127.0.0.1:3000/',
        token: 'tok',
      );
      expect(local.normalizedBaseUrl, 'http://127.0.0.1:3000');

      const broken = SilverBulletConfig(baseUrl: 'https://', token: 'tok');
      expect(broken.normalizedBaseUrl, isEmpty);
      expect(broken.isComplete, isFalse);
    });
  });

  group('groupSilverBulletBooks & 自然排序', () {
    test('忽略系统目录与根目录文件，去重规范化路径并按自然序排章', () {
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
          name: '/夏莉尔番外/2 第二章 六个铜子.md',
          lastModified: 200,
          size: 1200,
        ),
        SilverBulletFileEntry(
          name: '夏莉尔番外/2 第二章 六个铜子.md',
          lastModified: 205,
          size: 1205,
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

    test('忽略 ReadingNotes / reading_notes / _notes 笔记回写目录，避免自导入循环', () {
      final books = SilverBulletService.groupSilverBulletBooks(const [
        SilverBulletFileEntry(
          name: 'ReadingNotes/藏书塔.md',
          lastModified: 100,
          size: 400,
        ),
        SilverBulletFileEntry(
          name: 'reading_notes/另一本.md',
          lastModified: 100,
          size: 400,
        ),
        SilverBulletFileEntry(
          name: '_notes/草稿.md',
          lastModified: 100,
          size: 400,
        ),
        SilverBulletFileEntry(
          name: '藏书塔/01.md',
          lastModified: 200,
          size: 800,
        ),
      ]);

      expect(books, hasLength(1));
      expect(books.single.title, '藏书塔');
    });

    test('超长数字段与子目录路径排序满足严格传递性', () {
      const a = 'book/2.md';
      const b = 'book/10.md';
      const c = 'book/100000000000000000000.md';
      expect(compareNaturalPath(a, b), lessThan(0));
      expect(compareNaturalPath(b, c), lessThan(0));
      expect(compareNaturalPath(a, c), lessThan(0));

      expect(
        compareNaturalPath('book/a/01.md', 'book/a-b/01.md'),
        lessThan(0),
      );
    });
  });

  group('parseSilverBulletMarkdownChapter', () {
    test('提取一级标题并清理场景分隔线、图片与行内标记', () {
      const raw = '\uFEFF---\ntags: novel\n---\n\n'
          '# 第一章  **两个影子**\n\n'
          '上个礼拜，**旧石渠**出了怪事，变量 foo__bar__baz 保持原样。\n\n'
          '![插图说明](img.png)\n'
          '![[embed.png]]\n\n'
          '*  *  *\n\n'
          '参见 [[藏书塔与管理者的故事/01 第一章 长桌|长桌]] 与 [注释](https://example.com)。\n';

      final chapter = parseSilverBulletMarkdownChapter(
        raw,
        remotePath: '夏莉尔番外/01 第一章 两个影子.md',
        sortOrder: 0,
      );

      expect(chapter.title, '第一章 两个影子');
      expect(
        chapter.content.startsWith(
          '上个礼拜，旧石渠出了怪事，变量 foo__bar__baz 保持原样。',
        ),
        isTrue,
      );
      expect(chapter.content, contains('插图说明'));
      expect(chapter.content, isNot(contains('!插图说明')));
      expect(chapter.content, isNot(contains('embed.png')));
      expect(chapter.content, contains('\n***\n'));
      expect(chapter.content, contains('参见 长桌 与 注释。'));
      expect(chapter.content, isNot(contains('# 第一章')));
    });

    test('正文以 --- 分隔线起头时不被误当成 YAML frontmatter 删掉', () {
      const raw = '---\n\n第一段真正的小说正文。\n\n---\n\n第二段小说正文。';
      final chapter = parseSilverBulletMarkdownChapter(
        raw,
        remotePath: '新书/01 第一章 序幕.md',
        sortOrder: 0,
      );

      expect(chapter.title, '第一章 序幕');
      expect(chapter.content, contains('第一段真正的小说正文。'));
      expect(chapter.content, contains('第二段小说正文。'));
    });

    test('保留含 # 的标题（如 C#）并在缺少一级标题时回退文件名', () {
      final csharp = parseSilverBulletMarkdownChapter(
        '# C#\n\n正文。',
        remotePath: '笔记/01.md',
        sortOrder: 0,
      );
      expect(csharp.title, 'C#');

      final fallback = parseSilverBulletMarkdownChapter(
        '正文第一段。',
        remotePath: '新书/03 第三章 看家.md',
        sortOrder: 2,
      );
      expect(fallback.title, '第三章 看家');
      expect(fallback.content, '正文第一段。');
      expect(fallback.sortOrder, 2);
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

    test('重定向到 /.auth 或返回小写 <!doctype html> 登录页时给出明确认证错误', () async {
      final redirectDio = Dio()
        ..httpClientAdapter = _StubAdapter(
          (_) => ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['/.AUTH'],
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
            '<!doctype html><html><title>Login</title></html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
            },
          ),
        );
      final service2 = SilverBulletService(htmlDio);
      await expectLater(
        () => service2.readFile(config, '小说甲/01.md'),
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
