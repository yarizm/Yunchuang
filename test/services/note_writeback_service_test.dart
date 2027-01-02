import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/models/book_source.dart';
import 'package:yunchuang/services/note_service.dart';
import 'package:yunchuang/services/note_writeback_service.dart';
import 'package:yunchuang/services/silverbullet_service.dart';

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _MockAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  final sampleBook = Book(
    id: 1,
    title: '藏书塔与管理者的故事',
    author: '作者甲',
    filePath: '/tmp/book.txt',
    format: 'txt',
    fileSize: 1024,
    createdAt: DateTime.utc(2026, 12, 1),
    updatedAt: DateTime.utc(2026, 12, 1),
  );

  final sampleRows = [
    NoteExportRow(
      bookTitle: sampleBook.title,
      chapterTitle: '第一章 初见',
      tags: [Tag(id: 1, name: '人物', createdAt: DateTime.utc(2026, 12, 1))],
      note: Note(
        id: 10,
        bookId: 1,
        chapterId: 100,
        type: 'note',
        selectedText: '她推开高塔厚重的橡木门。',
        content: '这里埋下了管理员身份的伏笔。',
        color: 'yellow',
        createdAt: DateTime.utc(2026, 12, 20, 8, 30),
        updatedAt: DateTime.utc(2026, 12, 20, 8, 30),
      ),
    ),
    NoteExportRow(
      bookTitle: sampleBook.title,
      chapterTitle: '第一章 初见',
      note: Note(
        id: 11,
        bookId: 1,
        chapterId: 100,
        type: 'bookmark',
        positionStart: 5000,
        createdAt: DateTime.utc(2026, 12, 20, 9, 0),
        updatedAt: DateTime.utc(2026, 12, 20, 9, 0),
      ),
    ),
  ];

  test('buildBookNotesMarkdown 生成带 YAML 与章节分组的结构化 Markdown，默认排除书签', () {
    final md = NoteWritebackService.buildBookNotesMarkdown(
      book: sampleBook,
      rows: sampleRows,
      syncedAt: DateTime.utc(2026, 12, 31, 12, 0),
    );
    expect(md, contains('syncedBy: yunchuang'));
    expect(md, contains('noteCount: 1'));
    expect(md, contains('## 第一章 初见'));
    expect(md, contains('> 她推开高塔厚重的橡木门。'));
    expect(md, contains('这里埋下了管理员身份的伏笔。'));
    expect(md, contains('#人物'));
    expect(md, isNot(contains('书签位置')));

    final withBookmarks = NoteWritebackService.buildBookNotesMarkdown(
      book: sampleBook,
      rows: sampleRows,
      includeBookmarks: true,
      syncedAt: DateTime.utc(2026, 12, 31, 12, 0),
    );
    expect(withBookmarks, contains('noteCount: 2'));
    expect(withBookmarks, contains('书签位置'));
  });

  test('回写 SilverBullet 通过 PUT /.fs/<path> 携带认证头并写入 UTF-8 Markdown', () async {
    RequestOptions? captured;
    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    dio.httpClientAdapter = _MockAdapter((options) async {
      captured = options;
      return ResponseBody.fromString('ok', 200);
    });

    final service = NoteWritebackService(
      dio: dio,
      silverBullet: SilverBulletService(dio),
      now: () => DateTime.utc(2026, 12, 31, 12, 0),
    );
    const source = BookSourceConfig(
      id: 'sb-1',
      type: BookSourceType.silverbullet,
      name: '我的小说站',
      url: 'https://notes.example.com',
      token: 'secret-token',
    );

    final res = await service.syncBookNotes(
      source: source,
      book: sampleBook,
      rows: sampleRows,
      remotePath: 'ReadingNotes/藏书塔',
    );
    expect(res.remotePath, 'ReadingNotes/藏书塔.md');
    expect(res.noteCount, 1);
    expect(captured, isNotNull);
    expect(captured!.method, 'PUT');
    expect(
      captured!.uri.toString(),
      'https://notes.example.com/.fs/ReadingNotes/%E8%97%8F%E4%B9%A6%E5%A1%94.md',
    );
    expect(captured!.headers['Authorization'], 'Bearer secret-token');
    expect(captured!.headers['X-Sync-Mode'], 'true');
    expect(captured!.data.toString(), contains('# 《藏书塔与管理者的故事》读书笔记'));
  });

  test('回写 GitHub 自动读取已有文件 sha 并提交 Base64 内容更新', () async {
    final requests = <RequestOptions>[];
    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    dio.httpClientAdapter = _MockAdapter((options) async {
      requests.add(options);
      if (options.method == 'GET' && options.path.endsWith('/repos/u/r')) {
        return ResponseBody.fromString(
          jsonEncode({'default_branch': 'main'}),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      if (options.method == 'GET' && options.path.contains('/contents/')) {
        return ResponseBody.fromString(
          jsonEncode({'sha': 'old-blob-sha-123'}),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      if (options.method == 'PUT' && options.path.contains('/contents/')) {
        return ResponseBody.fromString(
          jsonEncode({'content': {'sha': 'new-blob-sha-456'}}),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      return ResponseBody.fromString('not found', 404);
    });

    final service = NoteWritebackService(
      dio: dio,
      now: () => DateTime.utc(2026, 12, 31, 12, 0),
    );
    const source = BookSourceConfig(
      id: 'gh-1',
      type: BookSourceType.github,
      name: '笔记仓库',
      url: 'u/r',
      token: 'ghp_testtoken',
      rootPath: 'vault',
    );

    final res = await service.syncBookNotes(
      source: source,
      book: sampleBook,
      rows: sampleRows,
      remotePath: 'ReadingNotes/book.md',
    );

    expect(res.updatedExisting, isTrue);
    expect(res.remotePath, 'vault/ReadingNotes/book.md');
    final put = requests.last;
    expect(put.method, 'PUT');
    final body = put.data as Map<String, dynamic>;
    expect(body['sha'], 'old-blob-sha-123');
    expect(body['branch'], 'main');
    final decodedContent = utf8.decode(base64Decode(body['content'] as String));
    expect(decodedContent, contains('这里埋下了管理员身份的伏笔。'));
  });

  test('无令牌 GitHub 或 OPDS/RSS 书源不支持回写', () {
    expect(
      NoteWritebackService.supportsWriteback(
        const BookSourceConfig(
          id: 'gh-ro',
          type: BookSourceType.github,
          name: '公开库',
          url: 'u/r',
        ),
      ),
      isFalse,
    );
    expect(
      NoteWritebackService.supportsWriteback(
        const BookSourceConfig(
          id: 'opds-1',
          type: BookSourceType.opds,
          name: 'OPDS',
          url: 'https://opds.example.com',
        ),
      ),
      isFalse,
    );
  });

  test('非法路径包含 .. 时直接拦截', () async {
    final service = NoteWritebackService();
    const source = BookSourceConfig(
      id: 'sb-1',
      type: BookSourceType.silverbullet,
      name: '站点',
      url: 'https://notes.example.com',
      token: 'tok',
    );
    await expectLater(
      () => service.syncBookNotes(
        source: source,
        book: sampleBook,
        rows: sampleRows,
        remotePath: '../escape.md',
      ),
      throwsA(isA<BookSourceException>()),
    );
  });

  test('无令牌 SilverBullet 不支持回写；末尾斜杠与 . 路径被拦截', () async {
    expect(
      NoteWritebackService.supportsWriteback(
        const BookSourceConfig(
          id: 'sb-no-token',
          type: BookSourceType.silverbullet,
          name: '未填令牌站点',
          url: 'https://notes.example.com',
        ),
      ),
      isFalse,
    );

    final service = NoteWritebackService();
    const source = BookSourceConfig(
      id: 'sb-1',
      type: BookSourceType.silverbullet,
      name: '站点',
      url: 'https://notes.example.com',
      token: 'tok',
    );
    for (final badPath in ['ReadingNotes/', '.', 'ReadingNotes/./a.md', 'a//b.md']) {
      await expectLater(
        () => service.syncBookNotes(
          source: source,
          book: sampleBook,
          rows: sampleRows,
          remotePath: badPath,
        ),
        throwsA(isA<BookSourceException>()),
      );
    }
  });

  test('YAML Frontmatter 正确转义换行符且 GitHub 遇到同名目录返回明确错误', () async {
    final multilineBook = Book(
      id: 2,
      title: '第一行\n第二行\t"书名"',
      author: '作者\r\n换名',
      filePath: '/tmp/b2.txt',
      format: 'txt',
      fileSize: 100,
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 1),
    );
    final md = NoteWritebackService.buildBookNotesMarkdown(
      book: multilineBook,
      rows: sampleRows,
      syncedAt: DateTime.utc(2026, 12, 31, 12, 0),
    );
    expect(md, contains(r'book: "第一行 第二行 \"书名\""'));
    expect(md, contains(r'author: "作者 换名"'));
    expect(md, isNot(contains('book: "第一行\n')));

    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    dio.httpClientAdapter = _MockAdapter((options) async {
      if (options.method == 'GET' && options.path.contains('/contents/')) {
        return ResponseBody.fromString(
          jsonEncode([
            {'name': 'child.md', 'type': 'file'},
          ]),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      return ResponseBody.fromString('not found', 404);
    });

    final service = NoteWritebackService(dio: dio);
    const source = BookSourceConfig(
      id: 'gh-dir',
      type: BookSourceType.github,
      name: '仓库',
      url: 'u/r',
      branch: 'main',
      token: 'ghp_tok',
    );
    await expectLater(
      () => service.syncBookNotes(
        source: source,
        book: sampleBook,
        rows: sampleRows,
        remotePath: 'ReadingNotes/conflict.md',
      ),
      throwsA(
        isA<BookSourceException>().having(
          (e) => e.message,
          'message',
          contains('目录同名'),
        ),
      ),
    );
  });
}
