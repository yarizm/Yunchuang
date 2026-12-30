import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 支持的在线书源协议类型。
enum BookSourceType {
  silverbullet('silverbullet', 'SilverBullet 站点'),
  github('github', 'GitHub 仓库'),
  opds('opds', 'OPDS 书库'),
  rss('rss', 'RSS / Atom 订阅');

  final String storageValue;
  final String label;

  const BookSourceType(this.storageValue, this.label);

  static BookSourceType fromStorage(String? value) {
    for (final item in values) {
      if (item.storageValue == value) return item;
    }
    return BookSourceType.silverbullet;
  }
}

/// 单个在线书源的配置。
///
/// 所有多书源偏好键均以 [keyPrefix]（`bookSource`）开头，并在备份导出时整组排除，
/// 避免访问令牌或账号密码随备份包外泄。
class BookSourceConfig {
  static const keyPrefix = 'bookSource';
  static const configsKey = '${keyPrefix}Configs';
  static const legacySilverBulletId = 'legacy-silverbullet';

  final String id;
  final BookSourceType type;
  final String name;
  final String url;
  final String token;
  final String username;
  final String branch;
  final String rootPath;
  final bool enabled;
  final bool autoSync;
  final bool autoImportNew;

  const BookSourceConfig({
    required this.id,
    required this.type,
    required this.name,
    required this.url,
    this.token = '',
    this.username = '',
    this.branch = '',
    this.rootPath = '',
    this.enabled = true,
    this.autoSync = true,
    this.autoImportNew = true,
  });

  bool get isComplete {
    if (url.trim().isEmpty) return false;
    // SilverBullet 通常需要令牌（公开站点允许留空但仍要求有 URL）；
    // GitHub 公开仓库与公开 OPDS/RSS 不强制填写令牌。
    return true;
  }

  String get displayName => name.trim().isNotEmpty ? name.trim() : url.trim();

  BookSourceConfig copyWith({
    String? id,
    BookSourceType? type,
    String? name,
    String? url,
    String? token,
    String? username,
    String? branch,
    String? rootPath,
    bool? enabled,
    bool? autoSync,
    bool? autoImportNew,
  }) {
    return BookSourceConfig(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      url: url ?? this.url,
      token: token ?? this.token,
      username: username ?? this.username,
      branch: branch ?? this.branch,
      rootPath: rootPath ?? this.rootPath,
      enabled: enabled ?? this.enabled,
      autoSync: autoSync ?? this.autoSync,
      autoImportNew: autoImportNew ?? this.autoImportNew,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.storageValue,
        'name': name,
        'url': url,
        'token': token,
        'username': username,
        'branch': branch,
        'rootPath': rootPath,
        'enabled': enabled,
        'autoSync': autoSync,
        'autoImportNew': autoImportNew,
      };

  factory BookSourceConfig.fromJson(Map<String, dynamic> json) {
    return BookSourceConfig(
      id: (json['id'] ?? '').toString().trim(),
      type: BookSourceType.fromStorage(json['type']?.toString()),
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      token: (json['token'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      branch: (json['branch'] ?? '').toString(),
      rootPath: (json['rootPath'] ?? '').toString(),
      enabled: json['enabled'] as bool? ?? true,
      autoSync: json['autoSync'] as bool? ?? true,
      autoImportNew: json['autoImportNew'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BookSourceConfig &&
          other.id == id &&
          other.type == type &&
          other.name == name &&
          other.url == url &&
          other.token == token &&
          other.username == username &&
          other.branch == branch &&
          other.rootPath == rootPath &&
          other.enabled == enabled &&
          other.autoSync == autoSync &&
          other.autoImportNew == autoImportNew;

  @override
  int get hashCode => Object.hash(
        id,
        type,
        name,
        url,
        token,
        username,
        branch,
        rootPath,
        enabled,
        autoSync,
        autoImportNew,
      );
}

enum RemoteBookKind {
  /// 由多章 Markdown/文本章节构成的连载书籍（SilverBullet / GitHub / RSS）。
  structuredChapters,

  /// 远端提供整本 EPUB/TXT/PDF 下载的文件型书籍（OPDS）。
  downloadableFile,
}

/// 远端单章引用与版本指纹（用于增量比对）。
class RemoteChapterRef {
  final String path;
  final String versionToken;
  final String fallbackTitle;

  /// RSS 等一次请求即可带回正文时直接附带，避免重复请求。
  final String? inlineContent;

  const RemoteChapterRef({
    required this.path,
    required this.versionToken,
    required this.fallbackTitle,
    this.inlineContent,
  });
}

/// 统一的远端书目描述模型。
class RemoteBookItem {
  final String sourceId;
  final BookSourceType sourceType;

  /// 跨版本稳定的逻辑标识键，供增量同步与 WebDAV 连载进度对齐共用。
  final String sourceKey;
  final String title;
  final String author;
  final String? description;
  final String? seriesName;
  final double? seriesIndex;
  final RemoteBookKind kind;

  /// 结构化章节列表（[RemoteBookKind.structuredChapters]）。
  final List<RemoteChapterRef> chapters;

  /// 远端封面路径或绝对 URL（可选）。
  final String? coverRef;
  final String? coverVersionToken;

  /// 整本下载链接、扩展名与版本标记（[RemoteBookKind.downloadableFile]）。
  final String? downloadUrl;
  final String? fileFormat;
  final String? fileVersionToken;

  const RemoteBookItem({
    required this.sourceId,
    required this.sourceType,
    required this.sourceKey,
    required this.title,
    this.author = '',
    this.description,
    this.seriesName,
    this.seriesIndex,
    required this.kind,
    this.chapters = const [],
    this.coverRef,
    this.coverVersionToken,
    this.downloadUrl,
    this.fileFormat,
    this.fileVersionToken,
  });

  int get chapterCount => chapters.length;

  /// 将逻辑 [sourceKey] 转为脱敏的 WebDAV 同步键，不暴露私密站点地址或仓库名。
  static String logicalSyncKeyFor(String sourceKey) {
    final digest = sha256.convert(utf8.encode(sourceKey)).toString();
    return 'src:${digest.substring(0, 32)}';
  }
}

class RemoteCoverPayload {
  final Uint8List bytes;
  final String extension;

  const RemoteCoverPayload({
    required this.bytes,
    required this.extension,
  });
}

/// 本地已同步的单章快照。
class BookSourceSyncedChapter {
  final String path;
  final String versionToken;
  final String title;

  const BookSourceSyncedChapter({
    required this.path,
    required this.versionToken,
    required this.title,
  });

  bool matches(RemoteChapterRef ref) =>
      path == ref.path && versionToken == ref.versionToken;

  Map<String, dynamic> toJson() => {
        'path': path,
        'versionToken': versionToken,
        'title': title,
      };

  factory BookSourceSyncedChapter.fromJson(Map<String, dynamic> json) {
    return BookSourceSyncedChapter(
      path: (json['path'] ?? '').toString(),
      versionToken: (json['versionToken'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
    );
  }
}

/// 单本远端书在本地的持久化同步记录。
class BookSourceBookState {
  final String sourceId;
  final String sourceKey;
  final String title;
  final int bookId;
  final DateTime lastSyncedAt;
  final String? fileVersionToken;
  final String? coverVersionToken;
  final List<BookSourceSyncedChapter> chapters;

  const BookSourceBookState({
    required this.sourceId,
    required this.sourceKey,
    required this.title,
    required this.bookId,
    required this.lastSyncedAt,
    this.fileVersionToken,
    this.coverVersionToken,
    this.chapters = const [],
  });

  Map<String, dynamic> toJson() => {
        'sourceId': sourceId,
        'sourceKey': sourceKey,
        'title': title,
        'bookId': bookId,
        'lastSyncedAt': lastSyncedAt.toUtc().toIso8601String(),
        if (fileVersionToken != null) 'fileVersionToken': fileVersionToken,
        if (coverVersionToken != null) 'coverVersionToken': coverVersionToken,
        'chapters': [for (final c in chapters) c.toJson()],
      };

  factory BookSourceBookState.fromJson(Map<String, dynamic> json) {
    final rawChapters = json['chapters'];
    final chapters = <BookSourceSyncedChapter>[];
    if (rawChapters is List) {
      for (final item in rawChapters) {
        if (item is Map) {
          chapters.add(
            BookSourceSyncedChapter.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      }
    }
    return BookSourceBookState(
      sourceId: (json['sourceId'] ?? '').toString(),
      sourceKey: (json['sourceKey'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      bookId: (json['bookId'] as num?)?.toInt() ?? 0,
      lastSyncedAt: DateTime.tryParse((json['lastSyncedAt'] ?? '').toString())
              ?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0),
      fileVersionToken: json['fileVersionToken']?.toString(),
      coverVersionToken: json['coverVersionToken']?.toString(),
      chapters: chapters,
    );
  }
}

enum BookSourceBookStatus {
  notImported,
  upToDate,
  hasUpdates,
  locallyDeleted,
}

class BookSourceBookOverview {
  final RemoteBookItem remoteBook;
  final BookSourceBookStatus status;
  final int? localBookId;
  final int localChapterCount;
  final int addedChapters;
  final int modifiedChapters;
  final int removedChapters;
  final DateTime? lastSyncedAt;

  const BookSourceBookOverview({
    required this.remoteBook,
    required this.status,
    this.localBookId,
    this.localChapterCount = 0,
    this.addedChapters = 0,
    this.modifiedChapters = 0,
    this.removedChapters = 0,
    this.lastSyncedAt,
  });

  bool get hasChapterChanges =>
      addedChapters > 0 || modifiedChapters > 0 || removedChapters > 0;
}

class BookSourceException implements Exception {
  final String message;

  const BookSourceException(this.message);

  @override
  String toString() => message;
}
