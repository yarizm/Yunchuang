import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/models/book_source.dart';
import 'package:yunchuang/services/book_source_adapters.dart';

void main() {
  group('BookSourceFormatHelpers', () {
    test('从 YAML Frontmatter 解析作者、简介与系列元数据', () {
      const md = '''---
author: "扬陌尘"
description: 藏书塔与管理者的故事
series: 藏书塔宇宙
seriesIndex: 1
---
# 目录
''';
      final meta = BookSourceFormatHelpers.parseYamlBookMetadata(md);
      expect(meta, isNotNull);
      expect(meta!.author, '扬陌尘');
      expect(meta.description, '藏书塔与管理者的故事');
      expect(meta.seriesName, '藏书塔宇宙');
      expect(meta.seriesIndex, 1.0);
    });
  });

  group('GitHubBookSourceAdapter', () {
    test('支持 owner/repo 与完整 GitHub tree URL 解析', () {
      const shortCfg = BookSourceConfig(
        id: 'g1',
        type: BookSourceType.github,
        name: '小说库',
        url: 'yarizm/my-novels',
        branch: 'main',
        rootPath: 'books/',
      );
      final loc1 = GitHubBookSourceAdapter.parseRepoLocation(shortCfg);
      expect(loc1.owner, 'yarizm');
      expect(loc1.repo, 'my-novels');
      expect(loc1.branch, 'main');
      expect(loc1.rootPath, 'books');

      const urlCfg = BookSourceConfig(
        id: 'g2',
        type: BookSourceType.github,
        name: 'URL',
        url: 'https://github.com/yarizm/my-novels/tree/dev/stories/cn',
      );
      final loc2 = GitHubBookSourceAdapter.parseRepoLocation(urlCfg);
      expect(loc2.owner, 'yarizm');
      expect(loc2.repo, 'my-novels');
      expect(loc2.branch, 'dev');
      expect(loc2.rootPath, 'stories/cn');
    });

    test('从 Git Tree 自动识别多本书、封面并按自然顺序排章', () {
      final adapter = GitHubBookSourceAdapter();
      const cfg = BookSourceConfig(
        id: 'gh-1',
        type: BookSourceType.github,
        name: 'GitHub',
        url: 'yarizm/novels',
      );

      final books = adapter.discoverBooksFromTree(
        config: cfg,
        owner: 'yarizm',
        repo: 'novels',
        branch: 'main',
        entries: const [
          (relPath: '.github/workflows/ci.yml', fullPath: '.github/workflows/ci.yml', sha: '0'),
          (relPath: '藏书塔/第10章.md', fullPath: '藏书塔/第10章.md', sha: 'sha10'),
          (relPath: '藏书塔/第2章.md', fullPath: '藏书塔/第2章.md', sha: 'sha2'),
          (relPath: '藏书塔/cover.jpg', fullPath: '藏书塔/cover.jpg', sha: 'shacover'),
          (relPath: '藏书塔/README.md', fullPath: '藏书塔/README.md', sha: 'shareadme'),
        ],
      );

      expect(books, hasLength(1));
      expect(books.first.title, '藏书塔');
      expect(books.first.coverRef, '藏书塔/cover.jpg');
      expect(books.first.chapters.map((c) => c.fallbackTitle).toList(), [
        '第2章',
        '第10章',
      ]);
      expect(books.first.chapters.first.versionToken, 'sha2');
    });

    test('平铺单书仓库回退为整库一本书', () {
      final adapter = GitHubBookSourceAdapter();
      const cfg = BookSourceConfig(
        id: 'gh-2',
        type: BookSourceType.github,
        name: '单书',
        url: 'yarizm/single-book',
      );
      final books = adapter.discoverBooksFromTree(
        config: cfg,
        owner: 'yarizm',
        repo: 'single-book',
        branch: 'main',
        entries: const [
          (relPath: 'README.md', fullPath: 'README.md', sha: 'r'),
          (relPath: '02.md', fullPath: '02.md', sha: 's2'),
          (relPath: '01.md', fullPath: '01.md', sha: 's1'),
        ],
      );
      expect(books, hasLength(1));
      expect(books.first.title, 'single-book');
      expect(books.first.chapters.map((c) => c.path).toList(), ['01.md', '02.md']);
    });

    test('存在 ReadingNotes 回写目录时不自导入，也不破坏平铺单书仓库识别', () {
      final adapter = GitHubBookSourceAdapter();
      const cfg = BookSourceConfig(
        id: 'gh-3',
        type: BookSourceType.github,
        name: '单书含笔记',
        url: 'yarizm/flat-novel',
      );
      final books = adapter.discoverBooksFromTree(
        config: cfg,
        owner: 'yarizm',
        repo: 'flat-novel',
        branch: 'main',
        entries: const [
          (relPath: '01.md', fullPath: '01.md', sha: 's1'),
          (relPath: '02.md', fullPath: '02.md', sha: 's2'),
          (
            relPath: 'ReadingNotes/flat-novel.md',
            fullPath: 'ReadingNotes/flat-novel.md',
            sha: 'rn1',
          ),
          (
            relPath: '_notes/memo.md',
            fullPath: '_notes/memo.md',
            sha: 'rn2',
          ),
        ],
      );
      expect(books, hasLength(1));
      expect(books.first.title, 'flat-novel');
      expect(books.first.chapters.map((c) => c.path).toList(), ['01.md', '02.md']);
    });
  });

  group('OpdsBookSourceAdapter', () {
    test('解析 OPDS Atom XML：优先选 EPUB、解析相对路径与封面', () {
      final adapter = OpdsBookSourceAdapter();
      const cfg = BookSourceConfig(
        id: 'opds-1',
        type: BookSourceType.opds,
        name: 'Calibre',
        url: 'https://books.example.com/opds/new',
      );
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Calibre Library</title>
  <entry>
    <id>urn:uuid:book-1</id>
    <title>三体</title>
    <updated>2026-12-29T10:00:00Z</updated>
    <author><name>刘慈欣</name></author>
    <summary type="html">&lt;p&gt;地球往事&lt;/p&gt;</summary>
    <link rel="http://opds-spec.org/image" href="/covers/1.jpg" type="image/jpeg"/>
    <link rel="http://opds-spec.org/acquisition" href="/download/1.pdf" type="application/pdf"/>
    <link rel="http://opds-spec.org/acquisition" href="/download/1.epub" type="application/epub+zip"/>
  </entry>
</feed>''';

      final books = adapter.parseOpdsFeed(
        config: cfg,
        feedUri: Uri.parse(cfg.url),
        xmlBody: xml,
      );
      expect(books, hasLength(1));
      final b = books.first;
      expect(b.title, '三体');
      expect(b.author, '刘慈欣');
      expect(b.description, '地球往事');
      expect(b.kind, RemoteBookKind.downloadableFile);
      expect(b.fileFormat, 'epub');
      expect(b.downloadUrl, 'https://books.example.com/download/1.epub');
      expect(b.coverRef, 'https://books.example.com/covers/1.jpg');
    });
  });

  group('RssBookSourceAdapter', () {
    test('解析 RSS 2.0 订阅并按发布时间正序排章', () {
      final adapter = RssBookSourceAdapter();
      const cfg = BookSourceConfig(
        id: 'rss-1',
        type: BookSourceType.rss,
        name: '连载订阅',
        url: 'https://novel.example.com/rss.xml',
      );
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>深夜书屋</title>
    <description>每日连载</description>
    <item>
      <title>第二章 归途</title>
      <guid>ch-2</guid>
      <pubDate>Tue, 29 Dec 2026 09:00:00 +0800</pubDate>
      <content:encoded><![CDATA[<p>第二章正文。</p>]]></content:encoded>
    </item>
    <item>
      <title>第一章 启程</title>
      <guid>ch-1</guid>
      <pubDate>Mon, 28 Dec 2026 09:00:00 +0800</pubDate>
      <description><![CDATA[<p>第一章正文。</p>]]></description>
    </item>
  </channel>
</rss>''';

      final books = adapter.parseFeed(
        config: cfg,
        feedUri: Uri.parse(cfg.url),
        xmlBody: xml,
      );
      expect(books, hasLength(1));
      expect(books.first.title, '深夜书屋');
      expect(
        books.first.chapters.map((c) => c.fallbackTitle).toList(),
        ['第一章 启程', '第二章 归途'],
      );
      expect(books.first.chapters.first.inlineContent, contains('第一章正文'));
    });
  });
}
