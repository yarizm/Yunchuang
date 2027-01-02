import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/app_database.dart';
import '../database/daos/book_dao.dart';
import '../database/daos/note_dao.dart';
import '../database/daos/progress_dao.dart';
import 'webdav_service.dart';

DateTime _truncateToUtcSeconds(DateTime value) {
  final utc = value.toUtc();
  return DateTime.fromMillisecondsSinceEpoch(
    (utc.millisecondsSinceEpoch ~/ 1000) * 1000,
    isUtc: true,
  );
}

/// 本地笔记/划线/书签删除墓碑（Tombstone）存储。
///
/// 跨端同步时用墓碑区分「从未存在」与「已被另一端删除」，避免删掉的笔记在
/// 下次同步时被远端重新复活；超过 [retention] 的陈旧墓碑会自动清理。
class ReadingStateTombstoneStore {
  static const storageKey = 'readingStateDeletedTombstones';
  static const retention = Duration(days: 90);

  final SharedPreferences? _preferences;
  final Map<String, Map<String, DateTime>> _memory;

  ReadingStateTombstoneStore(SharedPreferences preferences)
      : _preferences = preferences,
        _memory = _decodeAll(preferences.getString(storageKey));

  ReadingStateTombstoneStore.memory()
      : _preferences = null,
        _memory = <String, Map<String, DateTime>>{};

  Map<String, DateTime> tombstonesForBook(
    String bookHash, {
    DateTime? now,
  }) {
    final normalizedHash = bookHash.trim();
    if (normalizedHash.isEmpty) return const {};
    final entries = _memory[normalizedHash];
    if (entries == null || entries.isEmpty) return const {};
    final cutoff = _truncateToUtcSeconds((now ?? DateTime.now()).toUtc())
        .subtract(retention);
    return {
      for (final entry in entries.entries)
        if (!entry.value.isBefore(cutoff)) entry.key: entry.value,
    };
  }

  Future<void> recordDeletion({
    required String bookHash,
    required String noteKey,
    DateTime? deletedAt,
    DateTime? now,
  }) async {
    final normalizedHash = bookHash.trim();
    final normalizedKey = noteKey.trim();
    if (normalizedHash.isEmpty || normalizedKey.isEmpty) return;
    final stamp = _truncateToUtcSeconds((deletedAt ?? DateTime.now()).toUtc());
    final current = Map<String, DateTime>.from(
      tombstonesForBook(normalizedHash, now: now ?? stamp),
    );
    final existing = current[normalizedKey];
    if (existing == null || stamp.isAfter(existing)) {
      current[normalizedKey] = stamp;
    }
    await saveBookTombstones(normalizedHash, current, now: now ?? stamp);
  }

  /// 清除指定书目下某条记录的本地删除墓碑，并返回原有墓碑时间戳（若存在）。
  ///
  /// 用于用户删除书签或划线后在同秒内重新创建同键记录，避免下次同步被旧墓碑误删。
  Future<DateTime?> removeDeletion({
    required String bookHash,
    required String noteKey,
    DateTime? now,
  }) async {
    final normalizedHash = bookHash.trim();
    final normalizedKey = noteKey.trim();
    if (normalizedHash.isEmpty || normalizedKey.isEmpty) return null;
    final current = Map<String, DateTime>.from(
      tombstonesForBook(normalizedHash, now: now),
    );
    final previous = current.remove(normalizedKey);
    if (previous == null) return null;
    await saveBookTombstones(normalizedHash, current, now: now);
    return previous;
  }

  Future<void> saveBookTombstones(
    String bookHash,
    Map<String, DateTime> entries, {
    DateTime? now,
  }) async {
    final normalizedHash = bookHash.trim();
    if (normalizedHash.isEmpty) return;
    final cutoff = _truncateToUtcSeconds((now ?? DateTime.now()).toUtc())
        .subtract(retention);
    final pruned = <String, DateTime>{
      for (final entry in entries.entries)
        if (entry.key.trim().isNotEmpty && !entry.value.isBefore(cutoff))
          entry.key.trim(): _truncateToUtcSeconds(entry.value),
    };
    if (pruned.isEmpty) {
      _memory.remove(normalizedHash);
    } else {
      _memory[normalizedHash] = pruned;
    }
    await _persist();
  }

  Future<void> _persist() async {
    final prefs = _preferences;
    if (prefs == null) return;
    if (_memory.isEmpty) {
      await prefs.remove(storageKey);
      return;
    }
    final encoded = jsonEncode({
      for (final bookEntry in _memory.entries)
        bookEntry.key: {
          for (final noteEntry in bookEntry.value.entries)
            noteEntry.key: noteEntry.value.toUtc().toIso8601String(),
        },
    });
    await prefs.setString(storageKey, encoded);
  }

  static Map<String, Map<String, DateTime>> _decodeAll(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return <String, Map<String, DateTime>>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, Map<String, DateTime>>{};
      final result = <String, Map<String, DateTime>>{};
      for (final bookEntry in decoded.entries) {
        final hash = bookEntry.key.toString().trim();
        final value = bookEntry.value;
        if (hash.isEmpty || value is! Map) continue;
        final notesMap = <String, DateTime>{};
        for (final noteEntry in value.entries) {
          final key = noteEntry.key.toString().trim();
          final stampRaw = noteEntry.value;
          final parsed =
              stampRaw is String ? DateTime.tryParse(stampRaw) : null;
          if (key.isNotEmpty && parsed != null) {
            notesMap[key] = _truncateToUtcSeconds(parsed);
          }
        }
        if (notesMap.isNotEmpty) result[hash] = notesMap;
      }
      return result;
    } catch (_) {
      return <String, Map<String, DateTime>>{};
    }
  }
}

/// 轻量跨端同步结果摘要。
class ReadingStateSyncResult {
  final int matchedBooks;
  final int totalRemoteBooks;
  final int progressUpdated;
  final int notesImported;
  final int notesUpdated;
  final int notesDeleted;
  final int sessionsUpdated;

  const ReadingStateSyncResult({
    required this.matchedBooks,
    required this.totalRemoteBooks,
    required this.progressUpdated,
    required this.notesImported,
    required this.notesUpdated,
    this.notesDeleted = 0,
    this.sessionsUpdated = 0,
  });

  bool get hasLocalChanges =>
      progressUpdated > 0 ||
      notesImported > 0 ||
      notesUpdated > 0 ||
      notesDeleted > 0 ||
      sessionsUpdated > 0;

  String get summary {
    if (matchedBooks == 0) {
      return '同步完成：本机暂无可按校验和匹配的书籍';
    }
    final changes = <String>[
      if (progressUpdated > 0) '更新 $progressUpdated 本进度',
      if (notesImported > 0) '导入 $notesImported 条笔记/划线',
      if (notesUpdated > 0) '更新 $notesUpdated 条笔记',
      if (notesDeleted > 0) '同步删除 $notesDeleted 条记录',
      if (sessionsUpdated > 0) '合并 $sessionsUpdated 天阅读时长',
    ];
    if (changes.isEmpty) {
      return '同步完成：已对齐 $matchedBooks 本书的状态';
    }
    return '同步完成（$matchedBooks 本书）：${changes.join('，')}';
  }
}

class SyncedProgress {
  final int? chapterSortOrder;
  final String? chapterTitle;
  final double positionInChapter;
  final double percentage;
  final int totalReadingSeconds;
  final DateTime lastReadAt;

  const SyncedProgress({
    required this.chapterSortOrder,
    required this.chapterTitle,
    required this.positionInChapter,
    required this.percentage,
    required this.totalReadingSeconds,
    required this.lastReadAt,
  });

  Map<String, dynamic> toJson() => {
        if (chapterSortOrder != null) 'chapterSortOrder': chapterSortOrder,
        if (chapterTitle != null) 'chapterTitle': chapterTitle,
        'positionInChapter': positionInChapter,
        'percentage': percentage,
        'totalReadingSeconds': totalReadingSeconds,
        'lastReadAt': lastReadAt.toUtc().toIso8601String(),
      };

  static SyncedProgress? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final lastReadRaw = raw['lastReadAt'];
    final parsedLastReadAt =
        lastReadRaw is String ? DateTime.tryParse(lastReadRaw) : null;
    if (parsedLastReadAt == null) return null;
    final lastReadAt = _truncateToUtcSeconds(parsedLastReadAt);

    double clampUnit(Object? value) {
      if (value is! num || !value.isFinite) return 0.0;
      return value.toDouble().clamp(0.0, 1.0);
    }

    final sortRaw = raw['chapterSortOrder'];
    final secondsRaw = raw['totalReadingSeconds'];
    return SyncedProgress(
      chapterSortOrder: sortRaw is num ? sortRaw.toInt() : null,
      chapterTitle: raw['chapterTitle'] is String
          ? (raw['chapterTitle'] as String).trim()
          : null,
      positionInChapter: clampUnit(raw['positionInChapter']),
      percentage: clampUnit(raw['percentage']),
      totalReadingSeconds:
          secondsRaw is num && secondsRaw > 0 ? secondsRaw.toInt() : 0,
      lastReadAt: lastReadAt,
    );
  }
}

class SyncedNote {
  final String key;
  final String type;
  final int? chapterSortOrder;
  final String? chapterTitle;
  final String? selectedText;
  final String? content;
  final int? pageNumber;
  final int? positionStart;
  final int? positionEnd;
  final String? color;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SyncedNote({
    required this.key,
    required this.type,
    required this.chapterSortOrder,
    required this.chapterTitle,
    required this.selectedText,
    required this.content,
    required this.pageNumber,
    required this.positionStart,
    required this.positionEnd,
    this.color,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        if (chapterSortOrder != null) 'chapterSortOrder': chapterSortOrder,
        if (chapterTitle != null) 'chapterTitle': chapterTitle,
        if (selectedText != null) 'selectedText': selectedText,
        if (content != null) 'content': content,
        if (pageNumber != null) 'pageNumber': pageNumber,
        if (positionStart != null) 'positionStart': positionStart,
        if (positionEnd != null) 'positionEnd': positionEnd,
        if (color != null && color!.isNotEmpty) 'color': color,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  static SyncedNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final createdRaw = raw['createdAt'];
    final updatedRaw = raw['updatedAt'];
    final parsedCreatedAt =
        createdRaw is String ? DateTime.tryParse(createdRaw) : null;
    final parsedUpdatedAt =
        updatedRaw is String ? DateTime.tryParse(updatedRaw) : null;
    if (parsedCreatedAt == null || parsedUpdatedAt == null) return null;
    final createdAt = _truncateToUtcSeconds(parsedCreatedAt);
    final updatedAt = _truncateToUtcSeconds(parsedUpdatedAt);

    final typeRaw = raw['type'];
    final type = typeRaw is String &&
            (typeRaw == 'note' ||
                typeRaw == 'highlight' ||
                typeRaw == 'bookmark')
        ? typeRaw
        : 'note';
    final sortRaw = raw['chapterSortOrder'];
    final pageRaw = raw['pageNumber'];
    final startRaw = raw['positionStart'];
    final endRaw = raw['positionEnd'];
    final selectedText =
        raw['selectedText'] is String ? raw['selectedText'] as String : null;
    final content = raw['content'] is String ? raw['content'] as String : null;
    final colorRaw =
        raw['color'] is String ? (raw['color'] as String).trim() : null;
    final chapterSortOrder = sortRaw is num ? sortRaw.toInt() : null;
    final positionStart = startRaw is num ? startRaw.toInt() : null;
    final positionEnd = endRaw is num ? endRaw.toInt() : null;
    // 始终按规范字段重新计算指纹键，而非盲信 JSON 中持久化的 key：
    // 这样在指纹规则演进（例如旧版独立笔记升级）或远端文件被外部工具修改时，
    // 仍能与本机数据库推导出的键完全对齐，不会反复重复导入。
    final key = ReadingStateSyncService.noteSyncKey(
      type: type,
      chapterSortOrder: chapterSortOrder,
      positionStart: positionStart,
      positionEnd: positionEnd,
      selectedText: selectedText,
      createdAt: createdAt,
    );
    return SyncedNote(
      key: key,
      type: type,
      chapterSortOrder: chapterSortOrder,
      chapterTitle:
          raw['chapterTitle'] is String ? raw['chapterTitle'] as String : null,
      selectedText: selectedText,
      content: content,
      pageNumber: pageRaw is num ? pageRaw.toInt() : null,
      positionStart: positionStart,
      positionEnd: positionEnd,
      color: colorRaw != null && colorRaw.isNotEmpty ? colorRaw : null,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class SyncedBookState {
  static final _isoDatePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  final String title;
  final String? readingStatus;
  final SyncedProgress? progress;
  final List<SyncedNote> notes;
  final Map<String, DateTime> deletedNotes;
  final Map<String, int> readingSessions;

  const SyncedBookState({
    required this.title,
    required this.readingStatus,
    required this.progress,
    required this.notes,
    this.deletedNotes = const {},
    this.readingSessions = const {},
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        if (readingStatus != null) 'readingStatus': readingStatus,
        if (progress != null) 'progress': progress!.toJson(),
        'notes': [for (final note in notes) note.toJson()],
        if (deletedNotes.isNotEmpty)
          'deletedNotes': {
            for (final entry in deletedNotes.entries)
              entry.key: entry.value.toUtc().toIso8601String(),
          },
        if (readingSessions.isNotEmpty) 'readingSessions': readingSessions,
      };

  static SyncedBookState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final title = raw['title'] is String ? raw['title'] as String : '';
    final status =
        raw['readingStatus'] is String ? raw['readingStatus'] as String : null;
    final progress = SyncedProgress.fromJson(raw['progress']);
    final rawNotes = raw['notes'];
    final notes = <SyncedNote>[
      if (rawNotes is List)
        for (final item in rawNotes)
          if (SyncedNote.fromJson(item) case final SyncedNote note) note,
    ];
    final deletedNotes = <String, DateTime>{};
    final rawDeleted = raw['deletedNotes'];
    if (rawDeleted is Map) {
      for (final entry in rawDeleted.entries) {
        final key = entry.key.toString().trim();
        final value = entry.value;
        final parsed = value is String ? DateTime.tryParse(value) : null;
        if (key.isNotEmpty && parsed != null) {
          deletedNotes[key] = _truncateToUtcSeconds(parsed);
        }
      }
    }
    final readingSessions = <String, int>{};
    final rawSessions = raw['readingSessions'];
    if (rawSessions is Map) {
      for (final entry in rawSessions.entries) {
        final date = entry.key.toString().trim();
        final secs = entry.value;
        if (_isoDatePattern.hasMatch(date) && secs is num && secs > 0) {
          readingSessions[date] = secs.toInt();
        }
      }
    }
    return SyncedBookState(
      title: title,
      readingStatus: status,
      progress: progress,
      notes: notes,
      deletedNotes: deletedNotes,
      readingSessions: readingSessions,
    );
  }
}

/// 基于 `books.fileHash` 的轻量跨端同步：只在 WebDAV 读写一份几 KB 的
/// `reading_state.json`，不传输电子书原文件与词典，适合桌面与移动端接力阅读。
class ReadingStateSyncService {
  static const remoteFileName = 'reading_state.json';
  static const formatVersion = 1;

  final WebDavService _webDav;
  final BookDao _bookDao;
  final ProgressDao _progressDao;
  final NoteDao _noteDao;
  final ReadingStateTombstoneStore? _tombstoneStore;
  final Map<int, String> Function()? _logicalSyncKeyProvider;
  final DateTime Function() _now;

  ReadingStateSyncService({
    required WebDavService webDav,
    required BookDao bookDao,
    required ProgressDao progressDao,
    required NoteDao noteDao,
    ReadingStateTombstoneStore? tombstoneStore,
    Map<int, String> Function()? logicalSyncKeyProvider,
    DateTime Function()? now,
  })  : _webDav = webDav,
        _bookDao = bookDao,
        _progressDao = progressDao,
        _noteDao = noteDao,
        _tombstoneStore = tombstoneStore,
        _logicalSyncKeyProvider = logicalSyncKeyProvider,
        _now = now ?? DateTime.now;

  /// 为笔记/划线/书签生成跨设备稳定的指纹键。
  ///
  /// 划线（highlight）和批注（note）共用同一位置前缀 `an|`：如果一端划线、另一端
  /// 补充了批注使类型升级为 `note`，两端仍能识别为同一条记录并按 `updatedAt` 合并。
  /// 无引用且无起止位置的独立笔记改用 `sn|` + 创建秒级时间戳区分，避免同章或全书多条
  /// 独立笔记相互碰撞覆盖。
  static String noteSyncKey({
    required String type,
    required int? chapterSortOrder,
    required int? positionStart,
    required int? positionEnd,
    required String? selectedText,
    DateTime? createdAt,
  }) {
    if (type == 'bookmark') {
      return 'bm|${chapterSortOrder ?? -1}|${positionStart ?? -1}';
    }
    final normalizedQuote = (selectedText ?? '').trim();
    if (normalizedQuote.isEmpty &&
        positionStart == null &&
        positionEnd == null) {
      final createdSeconds = createdAt == null
          ? 0
          : createdAt.toUtc().millisecondsSinceEpoch ~/ 1000;
      return 'sn|${chapterSortOrder ?? -1}|$createdSeconds';
    }
    final quoteHash = normalizedQuote.isEmpty
        ? '0'
        : sha256
            .convert(utf8.encode(normalizedQuote))
            .toString()
            .substring(0, 16);
    return 'an|${chapterSortOrder ?? -1}|${positionStart ?? -1}|'
        '${positionEnd ?? -1}|$quoteHash';
  }

  Future<ReadingStateSyncResult> sync(WebDavConfig config) async {
    if (!config.isComplete) {
      throw const WebDavException('请先填写服务器地址与用户名');
    }

    final now = _truncateToUtcSeconds(_now().toUtc());
    final tombstoneCutoff = now.subtract(ReadingStateTombstoneStore.retention);

    final remoteText = await _webDav.readTextFile(config, remoteFileName);
    final remoteBooks = _decodeRemoteBooks(remoteText);
    final mergedBooks = Map<String, SyncedBookState>.from(remoteBooks);
    final logicalKeys =
        _logicalSyncKeyProvider?.call() ?? const <int, String>{};

    final localBooks = await _bookDao.getAllBooks();
    var matchedBooks = 0;
    var progressUpdated = 0;
    var notesImported = 0;
    var notesUpdated = 0;
    var notesDeleted = 0;
    var sessionsUpdated = 0;

    for (final book in localBooks) {
      final hash = await _ensureBookHash(book);
      final logicalKey = logicalKeys[book.id]?.trim();
      final syncKey = (logicalKey != null && logicalKey.isNotEmpty)
          ? logicalKey
          : hash;
      if (syncKey == null || syncKey.isEmpty) continue;
      matchedBooks++;

      final remoteState = remoteBooks[syncKey] ??
          (hash != null && hash.isNotEmpty && hash != syncKey
              ? remoteBooks[hash]
              : null);
      final chapters = await _bookDao.getChapterSummariesForBook(book.id);
      final chapterById = {for (final c in chapters) c.id: c};
      final chapterBySortOrder = {for (final c in chapters) c.sortOrder: c};
      final chapterByTitle = <String, Chapter>{};
      for (final c in chapters) {
        chapterByTitle.putIfAbsent(c.title.trim(), () => c);
      }

      Chapter? resolveLocalChapter(int? sortOrder, String? title) {
        final trimmedTitle = title?.trim();
        if (sortOrder != null) {
          final byOrder = chapterBySortOrder[sortOrder];
          if (byOrder != null) {
            if (trimmedTitle == null ||
                trimmedTitle.isEmpty ||
                byOrder.title.trim() == trimmedTitle) {
              return byOrder;
            }
            final byTitle = chapterByTitle[trimmedTitle];
            return byTitle ?? byOrder;
          }
        }
        if (trimmedTitle != null && trimmedTitle.isNotEmpty) {
          final byTitle = chapterByTitle[trimmedTitle];
          if (byTitle != null) return byTitle;
        }
        if (chapters.isEmpty) return null;
        if (sortOrder != null) {
          final clamped = sortOrder.clamp(0, chapters.length - 1).toInt();
          return chapters[clamped];
        }
        return null;
      }

      // 1. 合并阅读进度：lastReadAt 较新的一方决定章与章内位置；累计阅读秒数取 max。
      final localProgressRow = await _progressDao.getProgress(book.id);
      final localProgress = localProgressRow == null
          ? null
          : SyncedProgress(
              chapterSortOrder: localProgressRow.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]?.sortOrder,
              chapterTitle: localProgressRow.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]?.title,
              positionInChapter: localProgressRow.positionInChapter,
              percentage: localProgressRow.percentage,
              totalReadingSeconds: localProgressRow.totalReadingSeconds,
              lastReadAt: _truncateToUtcSeconds(localProgressRow.lastReadAt),
            );

      final remoteProgress = remoteState?.progress;
      SyncedProgress? mergedProgress;

      if (localProgress == null && remoteProgress == null) {
        mergedProgress = null;
      } else if (remoteProgress == null) {
        mergedProgress = localProgress;
      } else if (localProgress == null) {
        final targetChapter = resolveLocalChapter(
          remoteProgress.chapterSortOrder,
          remoteProgress.chapterTitle,
        );
        await _progressDao.saveProgress(
          bookId: book.id,
          chapterId: targetChapter?.id,
          positionInChapter: remoteProgress.positionInChapter,
          percentage: remoteProgress.percentage,
          totalReadingSeconds: remoteProgress.totalReadingSeconds,
          lastReadAt: remoteProgress.lastReadAt,
        );
        progressUpdated++;
        mergedProgress = remoteProgress;
      } else {
        final mergedSeconds = math.max(
          localProgress.totalReadingSeconds,
          remoteProgress.totalReadingSeconds,
        );
        final remoteIsNewer =
            remoteProgress.lastReadAt.isAfter(localProgress.lastReadAt);
        if (remoteIsNewer ||
            mergedSeconds > localProgress.totalReadingSeconds) {
          final winner = remoteIsNewer ? remoteProgress : localProgress;
          final targetChapter = remoteIsNewer
              ? resolveLocalChapter(
                  remoteProgress.chapterSortOrder,
                  remoteProgress.chapterTitle,
                )
              : (localProgressRow!.chapterId == null
                  ? null
                  : chapterById[localProgressRow.chapterId!]);
          final effectiveLastRead = remoteIsNewer
              ? remoteProgress.lastReadAt
              : localProgress.lastReadAt;
          await _progressDao.saveProgress(
            bookId: book.id,
            chapterId: targetChapter?.id,
            positionInChapter: winner.positionInChapter,
            percentage: winner.percentage,
            totalReadingSeconds: mergedSeconds,
            lastReadAt: effectiveLastRead,
          );
          progressUpdated++;
          mergedProgress = SyncedProgress(
            chapterSortOrder:
                targetChapter?.sortOrder ?? winner.chapterSortOrder,
            chapterTitle: targetChapter?.title ?? winner.chapterTitle,
            positionInChapter: winner.positionInChapter,
            percentage: winner.percentage,
            totalReadingSeconds: mergedSeconds,
            lastReadAt: effectiveLastRead,
          );
        } else {
          mergedProgress = localProgress;
        }
      }

      // 2. 合并按自然日阅读时长（reading_sessions）：每日取两端末值 max。
      final localSessions = await _progressDao.sessionsForBook(book.id);
      final mergedSessions = Map<String, int>.from(localSessions);
      for (final entry
          in (remoteState?.readingSessions ?? const <String, int>{}).entries) {
        final localSec = localSessions[entry.key] ?? 0;
        final mergedSec = math.max(localSec, entry.value);
        if (mergedSec > 0) {
          mergedSessions[entry.key] = mergedSec;
        }
        if (entry.value > localSec) {
          final changed = await _progressDao.mergeSessionSecondsMax(
            bookId: book.id,
            date: entry.key,
            seconds: entry.value,
          );
          if (changed) sessionsUpdated++;
        }
      }

      // 3. 合并笔记删除墓碑（LWW-Element-Set：墓碑时间戳 >= 笔记 updatedAt 时视为已删）。
      final mergedDeleted = <String, DateTime>{};
      void absorbTombstones(Map<String, DateTime> source) {
        for (final entry in source.entries) {
          if (entry.value.isBefore(tombstoneCutoff)) continue;
          final existing = mergedDeleted[entry.key];
          if (existing == null || entry.value.isAfter(existing)) {
            mergedDeleted[entry.key] = entry.value;
          }
        }
      }

      if (_tombstoneStore != null) {
        absorbTombstones(_tombstoneStore.tombstonesForBook(syncKey, now: now));
        if (hash != null && hash.isNotEmpty && hash != syncKey) {
          absorbTombstones(_tombstoneStore.tombstonesForBook(hash, now: now));
        }
      }
      if (remoteState != null) {
        absorbTombstones(remoteState.deletedNotes);
      }

      // 4. 合并笔记、划线与书签（结合删除墓碑与 updatedAt LWW 规则）。
      final localNoteRows = await _noteDao.getNotesForBook(book.id);
      final localByKey = <String, ({Note row, SyncedNote synced})>{};
      for (final row in localNoteRows) {
        final ch = row.chapterId == null ? null : chapterById[row.chapterId!];
        final createdAt = _truncateToUtcSeconds(row.createdAt);
        final updatedAt = _truncateToUtcSeconds(row.updatedAt);
        final key = noteSyncKey(
          type: row.type,
          chapterSortOrder: ch?.sortOrder,
          positionStart: row.positionStart,
          positionEnd: row.positionEnd,
          selectedText: row.selectedText,
          createdAt: createdAt,
        );

        final deletedAt = mergedDeleted[key];
        if (deletedAt != null) {
          if (!updatedAt.isAfter(deletedAt)) {
            await _noteDao.deleteNote(row.id);
            notesDeleted++;
            continue;
          }
          // 本机笔记在删除之后重新创建/编辑过，活跃版本胜出并清除旧墓碑。
          mergedDeleted.remove(key);
        }

        final synced = SyncedNote(
          key: key,
          type: row.type,
          chapterSortOrder: ch?.sortOrder,
          chapterTitle: ch?.title,
          selectedText: row.selectedText,
          content: row.content,
          pageNumber: row.pageNumber,
          positionStart: row.positionStart,
          positionEnd: row.positionEnd,
          color: row.color,
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        final existing = localByKey[key];
        if (existing == null ||
            synced.updatedAt.isAfter(existing.synced.updatedAt)) {
          localByKey[key] = (row: row, synced: synced);
        }
      }

      final mergedNotesByKey = <String, SyncedNote>{
        for (final entry in localByKey.entries) entry.key: entry.value.synced,
      };

      // 先对远端笔记按 key 去重（保留较新 updatedAt），避免远端重复条目导致本机重复入库。
      final remoteNotesByKey = <String, SyncedNote>{};
      for (final note in remoteState?.notes ?? const <SyncedNote>[]) {
        final existing = remoteNotesByKey[note.key];
        if (existing == null || note.updatedAt.isAfter(existing.updatedAt)) {
          remoteNotesByKey[note.key] = note;
        }
      }

      for (final remoteNote in remoteNotesByKey.values) {
        final deletedAt = mergedDeleted[remoteNote.key];
        if (deletedAt != null) {
          if (!remoteNote.updatedAt.isAfter(deletedAt)) {
            continue;
          }
          mergedDeleted.remove(remoteNote.key);
        }

        final localEntry = localByKey[remoteNote.key];
        if (localEntry == null) {
          final targetChapter = resolveLocalChapter(
            remoteNote.chapterSortOrder,
            remoteNote.chapterTitle,
          );
          await _noteDao.insertNote(
            NotesCompanion(
              bookId: Value(book.id),
              chapterId: Value(targetChapter?.id),
              type: Value(remoteNote.type),
              selectedText: Value(remoteNote.selectedText),
              content: Value(remoteNote.content),
              pageNumber: Value(remoteNote.pageNumber),
              positionStart: Value(remoteNote.positionStart),
              positionEnd: Value(remoteNote.positionEnd),
              color: Value(remoteNote.color),
              createdAt: Value(remoteNote.createdAt),
              updatedAt: Value(remoteNote.updatedAt),
            ),
          );
          notesImported++;
          mergedNotesByKey[remoteNote.key] = remoteNote;
        } else if (remoteNote.updatedAt.isAfter(localEntry.synced.updatedAt)) {
          final row = localEntry.row;
          if (row.content != remoteNote.content ||
              row.type != remoteNote.type ||
              row.color != remoteNote.color) {
            await _noteDao.updateNote(
              NotesCompanion(
                id: Value(row.id),
                bookId: Value(row.bookId),
                chapterId: Value(row.chapterId),
                type: Value(remoteNote.type),
                selectedText: Value(row.selectedText),
                content: Value(remoteNote.content),
                pageNumber: Value(row.pageNumber),
                positionStart: Value(row.positionStart),
                positionEnd: Value(row.positionEnd),
                color: Value(remoteNote.color),
                createdAt: Value(row.createdAt),
                updatedAt: Value(remoteNote.updatedAt),
              ),
            );
            notesUpdated++;
          }
          mergedNotesByKey[remoteNote.key] = remoteNote;
        }
      }

      if (_tombstoneStore != null) {
        await _tombstoneStore.saveBookTombstones(
          syncKey,
          mergedDeleted,
          now: now,
        );
        if (hash != null && hash.isNotEmpty && hash != syncKey) {
          await _tombstoneStore.saveBookTombstones(
            hash,
            const {},
            now: now,
          );
        }
      }

      final sortedMergedNotes = mergedNotesByKey.values.toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

      mergedBooks[syncKey] = SyncedBookState(
        title: book.title,
        readingStatus: book.readingStatus ?? remoteState?.readingStatus,
        progress: mergedProgress,
        notes: sortedMergedNotes,
        deletedNotes: mergedDeleted,
        readingSessions: mergedSessions,
      );
      if (hash != null && hash.isNotEmpty && hash != syncKey) {
        mergedBooks.remove(hash);
      }
    }

    final payload = const JsonEncoder.withIndent('  ').convert({
      'version': formatVersion,
      'updatedAt': now.toIso8601String(),
      'books': {
        for (final entry in mergedBooks.entries)
          entry.key: entry.value.toJson(),
      },
    });
    await _webDav.writeTextFile(config, remoteFileName, payload);

    return ReadingStateSyncResult(
      matchedBooks: matchedBooks,
      totalRemoteBooks: mergedBooks.length,
      progressUpdated: progressUpdated,
      notesImported: notesImported,
      notesUpdated: notesUpdated,
      notesDeleted: notesDeleted,
      sessionsUpdated: sessionsUpdated,
    );
  }

  Future<String?> _ensureBookHash(Book book) async {
    final existing = book.fileHash?.trim();
    if (existing != null && existing.isNotEmpty) return existing;
    final path = book.filePath.trim();
    if (path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      final digest = await sha256.bind(file.openRead()).first;
      final hash = digest.toString();
      await _bookDao.updateBookFileHash(book.id, hash);
      return hash;
    } catch (_) {
      return null;
    }
  }

  Map<String, SyncedBookState> _decodeRemoteBooks(String? rawText) {
    if (rawText == null || rawText.trim().isEmpty) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(rawText);
    } catch (_) {
      throw const WebDavException('远端进度文件损坏，无法解析 JSON');
    }
    if (decoded is! Map) {
      throw const WebDavException('远端进度文件格式无效');
    }
    final version = decoded['version'];
    if (version is int && version > formatVersion) {
      throw WebDavException('远端进度文件版本过新（v$version），请升级应用后再同步');
    }
    final booksRaw = decoded['books'];
    if (booksRaw is! Map) return const {};
    final result = <String, SyncedBookState>{};
    for (final entry in booksRaw.entries) {
      final hash = entry.key.toString().trim();
      if (hash.isEmpty) continue;
      final state = SyncedBookState.fromJson(entry.value);
      if (state != null) result[hash] = state;
    }
    return result;
  }
}

/// 轻量阅读状态静默自动同步协调器（启动应用 / 退出阅读页时触发）。
///
/// 偏好键不带 `webdav` 前缀，属于普通阅读偏好而非凭据。
/// 并发调用自动合并为单次在途同步，网络失败静默吞掉，绝不打断阅读流程。
class AutoReadingStateSyncService {
  static const enabledKey = 'autoReadingStateSync';
  static const lastSyncKey = 'autoReadingStateLastSyncAt';

  final SharedPreferences _preferences;
  final ReadingStateSyncService _syncService;
  final DateTime Function() _now;
  Future<ReadingStateSyncResult?>? _inFlight;

  AutoReadingStateSyncService({
    required SharedPreferences preferences,
    required ReadingStateSyncService syncService,
    DateTime Function()? now,
  })  : _preferences = preferences,
        _syncService = syncService,
        _now = now ?? DateTime.now;

  bool get enabled => _preferences.getBool(enabledKey) ?? false;

  DateTime? get lastSyncAt {
    final raw = _preferences.getString(lastSyncKey);
    if (raw == null) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  Future<void> setEnabled(bool value) =>
      _preferences.setBool(enabledKey, value);

  Future<ReadingStateSyncResult?> syncIfEnabled(WebDavConfig config) {
    if (!enabled || !config.isComplete) {
      return Future.value(null);
    }
    final existing = _inFlight;
    if (existing != null) return existing;

    final task = _runSilent(config);
    _inFlight = task;
    return task.whenComplete(() {
      if (identical(_inFlight, task)) _inFlight = null;
    });
  }

  Future<ReadingStateSyncResult?> _runSilent(WebDavConfig config) async {
    try {
      final result = await _syncService.sync(config);
      await _preferences.setString(
        lastSyncKey,
        _now().toUtc().toIso8601String(),
      );
      return result;
    } catch (_) {
      return null;
    }
  }
}
