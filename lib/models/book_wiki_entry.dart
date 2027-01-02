import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../providers/ai/agent_models.dart';

/// 本书「人物 / 设定档案」词条分类。
enum BookWikiCategory {
  character('character', '人物'),
  location('location', '地点'),
  organization('organization', '组织'),
  item('item', '物品'),
  lore('lore', '设定');

  final String storageValue;
  final String label;

  const BookWikiCategory(this.storageValue, this.label);

  static BookWikiCategory fromStorage(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) return value;
    }
    return BookWikiCategory.character;
  }
}

/// 单条书籍人物/设定档案词条，携带防剧透记录进度与可点击原文出处。
class BookWikiEntry {
  final String id;
  final int bookId;
  final String name;
  final BookWikiCategory category;
  final String summary;
  final List<String> aliases;
  final int? recordedChapterIndex;
  final String? recordedChapterTitle;
  final List<AiSourceReference> sourceReferences;

  /// 记录该词条是否在「允许全书」档位下创建或更新；切回防剧透档位时会自动隐藏以防剧透。
  final bool createdUnderFullBook;
  final DateTime updatedAt;

  const BookWikiEntry({
    required this.id,
    required this.bookId,
    required this.name,
    this.category = BookWikiCategory.character,
    required this.summary,
    this.aliases = const [],
    this.recordedChapterIndex,
    this.recordedChapterTitle,
    this.sourceReferences = const [],
    this.createdUnderFullBook = false,
    required this.updatedAt,
  });

  BookWikiEntry copyWith({
    String? id,
    int? bookId,
    String? name,
    BookWikiCategory? category,
    String? summary,
    List<String>? aliases,
    int? recordedChapterIndex,
    String? recordedChapterTitle,
    List<AiSourceReference>? sourceReferences,
    bool? createdUnderFullBook,
    DateTime? updatedAt,
  }) {
    return BookWikiEntry(
      id: id ?? this.id,
      bookId: bookId ?? this.bookId,
      name: name ?? this.name,
      category: category ?? this.category,
      summary: summary ?? this.summary,
      aliases: aliases ?? this.aliases,
      recordedChapterIndex: recordedChapterIndex ?? this.recordedChapterIndex,
      recordedChapterTitle: recordedChapterTitle ?? this.recordedChapterTitle,
      sourceReferences: sourceReferences ?? this.sourceReferences,
      createdUnderFullBook: createdUnderFullBook ?? this.createdUnderFullBook,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  bool isVisibleUnder({
    required SpoilerProtectionLevel spoilerLevel,
    int? currentChapterIndex,
  }) {
    if (spoilerLevel == SpoilerProtectionLevel.fullBook) return true;
    if (createdUnderFullBook) return false;
    if (recordedChapterIndex != null &&
        currentChapterIndex != null &&
        recordedChapterIndex! > currentChapterIndex) {
      return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'bookId': bookId,
        'name': name,
        'category': category.storageValue,
        'summary': summary,
        if (aliases.isNotEmpty) 'aliases': aliases,
        if (recordedChapterIndex != null)
          'recordedChapterIndex': recordedChapterIndex,
        if (recordedChapterTitle != null)
          'recordedChapterTitle': recordedChapterTitle,
        if (sourceReferences.isNotEmpty)
          'sourceReferences': [for (final r in sourceReferences) r.toJson()],
        'createdUnderFullBook': createdUnderFullBook,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory BookWikiEntry.fromJson(Map<String, dynamic> json) {
    final rawAliases = json['aliases'];
    final aliases = rawAliases is List
        ? rawAliases
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];
    final rawRefs = json['sourceReferences'];
    final refs = <AiSourceReference>[];
    if (rawRefs is List) {
      for (final item in rawRefs) {
        if (item is Map) {
          refs.add(
            AiSourceReference.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      }
    }
    final parsedDate = DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return BookWikiEntry(
      id: (json['id'] ?? '').toString().trim(),
      bookId: (json['bookId'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString().trim(),
      category: BookWikiCategory.fromStorage(json['category']?.toString()),
      summary: (json['summary'] ?? '').toString().trim(),
      aliases: aliases,
      recordedChapterIndex: (json['recordedChapterIndex'] as num?)?.toInt(),
      recordedChapterTitle: json['recordedChapterTitle']?.toString(),
      sourceReferences: refs,
      createdUnderFullBook: json['createdUnderFullBook'] == true,
      updatedAt: parsedDate,
    );
  }
}

/// 经防剧透边界过滤后的书籍设定档案视图。
class BookWikiVisibilityResult {
  final List<BookWikiEntry> visible;
  final int hiddenSpoilerCount;

  const BookWikiVisibilityResult({
    required this.visible,
    required this.hiddenSpoilerCount,
  });
}

/// 书籍人物/设定档案存储（存于 SharedPreferences，随全量 ZIP 备份导出与恢复）。
class BookWikiStore {
  static const storageKey = 'bookWikiEntriesV1';
  static const _uuid = Uuid();

  final SharedPreferences _preferences;
  final DateTime Function() _now;

  BookWikiStore(
    this._preferences, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  List<BookWikiEntry> entriesForBook(int bookId) {
    final all = _loadAll();
    final list = all[bookId] ?? const <BookWikiEntry>[];
    final sorted = [...list]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(sorted);
  }

  BookWikiVisibilityResult visibleEntriesForBook(
    int bookId, {
    required SpoilerProtectionLevel spoilerLevel,
    int? currentChapterIndex,
  }) {
    final all = entriesForBook(bookId);
    final visible = <BookWikiEntry>[];
    var hidden = 0;
    for (final entry in all) {
      if (entry.isVisibleUnder(
        spoilerLevel: spoilerLevel,
        currentChapterIndex: currentChapterIndex,
      )) {
        visible.add(entry);
      } else {
        hidden++;
      }
    }
    return BookWikiVisibilityResult(
      visible: List.unmodifiable(visible),
      hiddenSpoilerCount: hidden,
    );
  }

  Future<BookWikiEntry> upsertEntry({
    String? id,
    required int bookId,
    required String name,
    required BookWikiCategory category,
    required String summary,
    List<String> aliases = const [],
    int? recordedChapterIndex,
    String? recordedChapterTitle,
    List<AiSourceReference> sourceReferences = const [],
    bool createdUnderFullBook = false,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', '词条名称不能为空');
    }
    final all = _loadAll();
    final list = [...(all[bookId] ?? const <BookWikiEntry>[])];

    bool isVisibleForCaller(BookWikiEntry entry) {
      if (createdUnderFullBook) return true;
      if (entry.createdUnderFullBook) return false;
      if (recordedChapterIndex != null &&
          entry.recordedChapterIndex != null &&
          entry.recordedChapterIndex! > recordedChapterIndex) {
        return false;
      }
      return true;
    }

    // 若未指定 id，仅按同名（忽略大小写）更新当前可见边界内的已有词条，
    // 绝不与被防剧透隐藏的后续章节/全书词条合并，防止泄露未读出处或覆盖高进度档案。
    int existingIndex = -1;
    if (id != null && id.isNotEmpty) {
      existingIndex = list.indexWhere((e) => e.id == id);
    } else {
      final lower = trimmedName.toLowerCase();
      existingIndex = list.indexWhere(
        (e) => e.name.toLowerCase() == lower && isVisibleForCaller(e),
      );
    }

    final existing = existingIndex >= 0 ? list[existingIndex] : null;
    final cleanAliases = aliases
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e != trimmedName)
        .toSet()
        .toList(growable: false);

    // 合并来源出处（按 title + chapterId + snippet 去重）；仅从对当前边界可见的旧词条继承出处。
    final canInheritExistingRefs =
        existing != null && sourceReferences.isEmpty && isVisibleForCaller(existing);
    final mergedRefs = <AiSourceReference>[];
    final seenRefKeys = <String>{};
    for (final ref in [
      ...sourceReferences,
      if (canInheritExistingRefs) ...existing.sourceReferences,
    ]) {
      final key = '${ref.chapterId}:${ref.title}:${ref.snippet}';
      if (seenRefKeys.add(key)) {
        mergedRefs.add(ref);
      }
    }

    // 保守处理边界：若显式编辑已有词条，不因传入更早章节而放宽其防剧透边界。
    final effectiveFullBook = createdUnderFullBook ||
        (existing != null && existing.createdUnderFullBook);
    int? effectiveChapterIndex = recordedChapterIndex ?? existing?.recordedChapterIndex;
    String? effectiveChapterTitle =
        recordedChapterTitle ?? existing?.recordedChapterTitle;
    if (existing != null &&
        existing.recordedChapterIndex != null &&
        effectiveChapterIndex != null &&
        existing.recordedChapterIndex! > effectiveChapterIndex) {
      effectiveChapterIndex = existing.recordedChapterIndex;
      effectiveChapterTitle = existing.recordedChapterTitle ?? effectiveChapterTitle;
    }

    final next = BookWikiEntry(
      id: existing?.id ?? (id != null && id.isNotEmpty ? id : _uuid.v4()),
      bookId: bookId,
      name: trimmedName,
      category: category,
      summary: summary.trim(),
      aliases: cleanAliases,
      recordedChapterIndex: effectiveChapterIndex,
      recordedChapterTitle: effectiveChapterTitle,
      sourceReferences: mergedRefs,
      createdUnderFullBook: effectiveFullBook,
      updatedAt: _now().toUtc(),
    );

    if (existingIndex >= 0) {
      list[existingIndex] = next;
    } else {
      list.add(next);
    }
    all[bookId] = list;
    await _saveAll(all);
    return next;
  }

  Future<void> deleteEntry(int bookId, String entryId) async {
    final all = _loadAll();
    final list = all[bookId];
    if (list == null) return;
    final next = list.where((e) => e.id != entryId).toList(growable: false);
    if (next.isEmpty) {
      all.remove(bookId);
    } else {
      all[bookId] = next;
    }
    await _saveAll(all);
  }

  Future<void> deleteAllForBook(int bookId) async {
    final all = _loadAll();
    if (!all.containsKey(bookId)) return;
    all.remove(bookId);
    await _saveAll(all);
  }

  Map<int, List<BookWikiEntry>> _loadAll() {
    final raw = _preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <int, List<BookWikiEntry>>{};
      for (final entry in decoded.entries) {
        final bookId = int.tryParse(entry.key.toString());
        if (bookId == null || bookId <= 0) continue;
        final items = entry.value;
        if (items is! List) continue;
        final parsed = <BookWikiEntry>[];
        for (final item in items) {
          if (item is Map) {
            final wiki = BookWikiEntry.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            );
            if (wiki.id.isNotEmpty && wiki.name.isNotEmpty) {
              parsed.add(wiki);
            }
          }
        }
        if (parsed.isNotEmpty) {
          result[bookId] = parsed;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveAll(Map<int, List<BookWikiEntry>> all) async {
    if (all.isEmpty) {
      await _preferences.remove(storageKey);
      return;
    }
    final payload = <String, dynamic>{
      for (final entry in all.entries)
        '${entry.key}': [for (final item in entry.value) item.toJson()],
    };
    await _preferences.setString(storageKey, jsonEncode(payload));
  }

  /// 从用户的提问文本中尝试提取默认词条名（如「夏莉尔是谁？」→「夏莉尔」）。
  static String guessEntityNameFromQuestion(
    String? question, {
    String? selectedText,
  }) {
    final selection = selectedText?.trim() ?? '';
    if (selection.isNotEmpty && selection.length <= 20 && !selection.contains('\n')) {
      return selection;
    }
    var q = question?.trim() ?? '';
    if (q.isEmpty) return '';
    q = q.replaceAll(RegExp(r'[？?！!。.,，\s]+$'), '');
    q = q.replaceFirst(
      RegExp(r'^(?:请问|帮我查一下|介绍一下|解释一下|什么是|谁是)\s*'),
      '',
    );
    q = q.replaceFirst(
      RegExp(r'(?:是谁|是什么人|是什么组织|是什么地方|是什么|有什么能力|的背景|的设定|档案|介绍)$'),
      '',
    );
    q = q.trim().replaceAll(RegExp(r'^[「『《“"]+|[」』》”"]+$'), '').trim();
    return q.length <= 24 ? q : '';
  }

  /// 生成严格遵守已读边界的「前情提要」快捷提示词。
  static String buildSpoilerFreeRecapPrompt({
    required SpoilerProtectionLevel spoilerLevel,
    int? currentChapterIndex,
    String? currentChapterTitle,
  }) {
    final chapterHint = currentChapterTitle != null && currentChapterTitle.trim().isNotEmpty
        ? '（当前读到：${currentChapterTitle.trim()}）'
        : (currentChapterIndex != null ? '（当前读到第 ${currentChapterIndex + 1} 章）' : '');
    final boundaryRule = spoilerLevel == SpoilerProtectionLevel.fullBook
        ? '请重点梳理当前进度之前的情节脉络，不要提前剧透后续发展。'
        : '请严格仅基于已读边界以内的正文与笔记工具结果回顾前情，绝不可推测或引入任何未读章节的内容。';
    return '请帮我做一次「前情提要」$chapterHint：\n'
        '1. 请先按需调用工具查看当前阅读上下文、前面已读章节的摘录以及我的本书笔记。\n'
        '2. $boundaryRule\n'
        '3. 请按以下结构简明输出：\n'
        '   - **剧情回顾**：3～5 条最关键的近期事件脉络\n'
        '   - **人物近况**：当前主线相关人物的状态与关系变化\n'
        '   - **待解伏笔**：目前已经埋下、尚未揭晓的悬念\n'
        '请尽量在回答中保留对应章节出处，方便我点击跳回原文。';
  }
}
