import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/parsers/markdown_parser.dart';
import 'package:yunchuang/services/book_service.dart';

void main() {
  group('MarkdownParser.parseSingleFile', () {
    test('提取 YAML 元数据、按二级标题分章并忽略代码块内的井号', () {
      const md = '''---
title: 青山录
author: 墨客
description: 一部 Markdown 测试长篇
series: 山海卷
seriesIndex: 2
---

# 青山录

这是简短前言。

## 第一章 初入山门

主角走上**石阶**，看见[[白玉牌坊|山门]]与 [古碑](https://example.com)。

```python
# 代码块里的注释不应切出新章
## 也不应被当作二级标题
print("hello")
```

## 第二章 夜雨听风

> 夜色渐深，雨打芭蕉。

---

天明再行。
''';

      final parsed = MarkdownParser.parseSingleFile(
        md,
        fallbackTitle: 'fallback',
      );

      expect(parsed.metadata.title, '青山录');
      expect(parsed.metadata.author, '墨客');
      expect(parsed.metadata.description, '一部 Markdown 测试长篇');
      expect(parsed.seriesName, '山海卷');
      expect(parsed.seriesIndex, 2.0);
      expect(parsed.chapters.length, 3);
      expect(parsed.chapters[0].title, '前言');
      expect(parsed.chapters[0].content, '这是简短前言。');
      expect(parsed.chapters[1].title, '第一章 初入山门');
      expect(parsed.chapters[1].content, contains('石阶'));
      expect(parsed.chapters[1].content, contains('山门'));
      expect(parsed.chapters[1].content, contains('# 代码块里的注释不应切出新章'));
      expect(parsed.chapters[1].content, isNot(contains('**石阶**')));
      expect(parsed.chapters[2].title, '第二章 夜雨听风');
      expect(parsed.chapters[2].content, contains('夜色渐深，雨打芭蕉。'));
      expect(parsed.chapters[2].content, contains('***'));
    });

    test('正文开头的 --- 分隔线不会被误判为 YAML Frontmatter 静默删段', () {
      const md = '''---
第一章 雨夜
窗外下起大雨。
---
次日清晨。
''';

      final parsed = MarkdownParser.parseSingleFile(
        md,
        fallbackTitle: '雨夜记',
      );

      expect(parsed.metadata.title, '雨夜记');
      final allText = parsed.chapters.map((c) => '${c.title}\n${c.content}').join('\n');
      expect(allText, contains('窗外下起大雨。'));
      expect(allText, contains('次日清晨。'));
    });
  });

  group('MarkdownParser.parseDirectory & BookService 导入', () {
    late Directory tempDir;
    late AppDatabase db;
    late BookDao bookDao;
    late BookService bookService;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('yunchuang_md_test_');
      db = AppDatabase.connect(NativeDatabase.memory());
      bookDao = BookDao(db);
      final appDir = Directory(p.join(tempDir.path, 'app_data'))..createSync();
      bookService = BookService(
        bookDao,
        appDirectoryProvider: () async => appDir,
      );
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('单文件 .md 通过 BookService.importBook 导入为可读纯文本书籍', () async {
      final mdFile = File(p.join(tempDir.path, 'demo.md'));
      await mdFile.writeAsString('''---
title: 浮生散记
author: 测试作者
---

# 第一章 开端

第一段正文内容。

# 第二章 尾声

第二段正文内容。
''');

      final book = await bookService.importBook(mdFile.path);
      expect(book.title, '浮生散记');
      expect(book.author, '测试作者');
      expect(book.format, 'txt');

      final chapters = await bookDao.getChaptersForBook(book.id);
      expect(chapters.length, 2);
      expect(chapters[0].title, '第一章 开端');
      expect(chapters[1].title, '第二章 尾声');
    });

    test('Markdown 文件夹自然排序、读取元数据占位与封面图并导入为单本书', () async {
      final novelDir = Directory(p.join(tempDir.path, '星海游记'))..createSync();
      // 元数据占位文件
      await File(p.join(novelDir.path, '星海游记.md')).writeAsString('''---
author: 远航者
description: 跨星系旅途记录
series: 远航三部曲
seriesIndex: 1
---
''');
      // 封面文件
      await File(p.join(novelDir.path, 'cover.png')).writeAsBytes([137, 80, 78, 71]);
      // 故意乱序创建 10 与 2，验证自然排序
      await File(p.join(novelDir.path, '10-终章.md')).writeAsString('# 第十章 归航\n\n抵达母星。');
      await File(p.join(novelDir.path, '2-启程.md')).writeAsString('# 第二章 跃迁\n\n引擎启动。');
      await File(p.join(novelDir.path, '1-序幕.md')).writeAsString('# 第一章 港湾\n\n准备出发。');
      // 隐藏目录应忽略
      final hiddenDir = Directory(p.join(novelDir.path, '.obsidian'))..createSync();
      await File(p.join(hiddenDir.path, 'secret.md')).writeAsString('# 应忽略');

      final book = await bookService.importMarkdownDirectory(novelDir.path);
      expect(book.title, '星海游记');
      expect(book.author, '远航者');
      expect(book.description, '跨星系旅途记录');
      expect(book.seriesName, '远航三部曲');
      expect(book.seriesIndex, 1.0);
      expect(book.coverPath, isNotNull);
      expect(book.format, 'txt');

      final chapters = await bookDao.getChaptersForBook(book.id);
      expect(
        chapters.map((c) => c.title).toList(),
        ['第一章 港湾', '第二章 跃迁', '第十章 归航'],
      );
    });

    test('单文件解析支持行内三反引号、混合围栏、YAML 块标量与斜体清理', () {
      const md = '''---
title: 块标量测试
author: 墨客
meta:
  nested: true
description: |
  第一行简介
  第二行简介
---

# 第一章 起点

行内代码 ```inline``` 不应开启围栏，这里有 ***粗斜体*** 和 *斜体* 以及 snake_case_var。

~~~~markdown
```
## 围栏内的假标题不应切章
```
~~~~

# 第二章 终点

抵达终章正文。
''';
      final parsed = MarkdownParser.parseSingleFile(md, fallbackTitle: '回退');
      expect(parsed.metadata.title, '块标量测试');
      expect(parsed.metadata.description, '第一行简介\n第二行简介');
      expect(parsed.chapters, hasLength(2));
      expect(parsed.chapters[0].title, '第一章 起点');
      expect(parsed.chapters[0].content, contains('粗斜体'));
      expect(parsed.chapters[0].content, contains('斜体'));
      expect(parsed.chapters[0].content, contains('snake_case_var'));
      expect(parsed.chapters[0].content, isNot(contains('*斜体*')));
      expect(parsed.chapters[0].content, contains('## 围栏内的假标题不应切章'));
      expect(parsed.chapters[1].title, '第二章 终点');
    });

    test('目录导入优先采用伴随文件元数据且第一章 title 不覆盖书名，支持 .markdown 与空章过滤',
        () async {
      final dir = Directory(p.join(tempDir.path, '长安夜话'))..createSync();
      await File(p.join(dir.path, 'index.markdown')).writeAsString('''---
author: 伴随作者
description: 伴随简介
---
''');
      await File(p.join(dir.path, '01-开篇.markdown')).writeAsString('''---
title: 第一章的Frontmatter标题
author: 章节作者不应覆盖
---

# 第一章 夜雨

长安城灯火初上。
''');
      // 仅含标题无正文的文件应被跳过
      await File(p.join(dir.path, '02-空章.md')).writeAsString('# 第二章 空章\n\n');

      final parsed = await MarkdownParser.parseDirectory(dir.path);
      expect(parsed.metadata.title, '长安夜话');
      expect(parsed.metadata.author, '伴随作者');
      expect(parsed.metadata.description, '伴随简介');
      expect(parsed.chapters, hasLength(1));
      expect(parsed.chapters.single.title, '第一章 夜雨');

      // 全空目录应报错
      final emptyDir = Directory(p.join(tempDir.path, '全空目录'))..createSync();
      await File(p.join(emptyDir.path, '01.md')).writeAsString('# 仅标题\n');
      await expectLater(
        () => MarkdownParser.parseDirectory(emptyDir.path),
        throwsArgumentError,
      );
    });

    test('目录重导章节哈希一致时复用书籍并回填新增封面与作者信息', () async {
      final dir = Directory(p.join(tempDir.path, '重导之书'))..createSync();
      await File(p.join(dir.path, '01.md')).writeAsString('# 第一章\n\n相同正文内容。');

      final first = await bookService.importMarkdownDirectory(dir.path);
      expect(first.coverPath, isNull);
      expect(first.author, isEmpty);

      // 后来补上伴随元数据与封面再重导
      await File(p.join(dir.path, 'index.md')).writeAsString('''---
author: 补齐作者
description: 补齐简介
---
''');
      await File(p.join(dir.path, 'cover.png')).writeAsBytes([137, 80, 78, 71]);

      final second = await bookService.importMarkdownDirectory(dir.path);
      expect(second.id, first.id);
      expect(second.author, '补齐作者');
      expect(second.description, '补齐简介');
      expect(second.coverPath, isNotNull);
      expect((await bookDao.getAllBooks()), hasLength(1));
    });
  });
}
