import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/text_cleanup_rule.dart';
import '../services/text_cleanup_service.dart';
import 'preferences_provider.dart';

class TextCleanupRulesNotifier extends Notifier<List<TextCleanupRule>> {
  static const storageKey = 'textCleanupRules';
  static const _uuid = Uuid();

  @override
  List<TextCleanupRule> build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return TextCleanupService.decodeList(prefs.getString(storageKey));
  }

  void _save(List<TextCleanupRule> next) {
    state = List.unmodifiable(next);
    ref
        .read(sharedPreferencesProvider)
        .setString(storageKey, TextCleanupService.encodeList(next));
  }

  void addRule({
    required String name,
    required String pattern,
    String replacement = '',
    bool isRegex = false,
    bool caseSensitive = true,
    bool enabled = true,
    int? bookId,
    TextCleanupScope scope = TextCleanupScope.display,
  }) {
    final rule = TextCleanupRule(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? pattern : name.trim(),
      pattern: pattern,
      replacement: replacement,
      isRegex: isRegex,
      caseSensitive: caseSensitive,
      enabled: enabled,
      bookId: bookId,
      scope: scope,
    );
    _save([...state, rule]);
  }

  void updateRule(TextCleanupRule updated) {
    _save([
      for (final rule in state)
        if (rule.id == updated.id) updated else rule,
    ]);
  }

  void toggleRule(String id, bool enabled) {
    _save([
      for (final rule in state)
        if (rule.id == id) rule.copyWith(enabled: enabled) else rule,
    ]);
  }

  void removeRule(String id) {
    _save([
      for (final rule in state)
        if (rule.id != id) rule,
    ]);
  }

  /// 添加内置模板；若同范围已有相同 pattern 则跳过。
  bool addPreset(TextCleanupRule preset, {int? bookId}) {
    final exists = state.any(
      (rule) =>
          rule.bookId == bookId &&
          rule.pattern == preset.pattern &&
          rule.isRegex == preset.isRegex &&
          rule.scope == preset.scope,
    );
    if (exists) return false;
    addRule(
      name: preset.name,
      pattern: preset.pattern,
      replacement: preset.replacement,
      isRegex: preset.isRegex,
      caseSensitive: preset.caseSensitive,
      bookId: bookId,
      scope: preset.scope,
    );
    return true;
  }
}

final textCleanupRulesProvider =
    NotifierProvider<TextCleanupRulesNotifier, List<TextCleanupRule>>(
  TextCleanupRulesNotifier.new,
);

List<TextCleanupRule> _filterEffectiveRules(
  List<TextCleanupRule> all,
  int bookId,
  bool Function(TextCleanupRule rule) predicate,
) {
  final globals = <TextCleanupRule>[];
  final locals = <TextCleanupRule>[];
  for (final rule in all) {
    if (!rule.enabled || !predicate(rule)) continue;
    if (rule.bookId == null) {
      globals.add(rule);
    } else if (rule.bookId == bookId) {
      locals.add(rule);
    }
  }
  return [...globals, ...locals];
}

/// 返回当前书籍在正文显示阶段生效的净化规则（全局在前，本书专属在后）。
final effectiveTextCleanupRulesProvider =
    Provider.family<List<TextCleanupRule>, int>((ref, bookId) {
  final all = ref.watch(textCleanupRulesProvider);
  return _filterEffectiveRules(all, bookId, (rule) => rule.appliesToDisplay);
});

/// 返回当前书籍在听书（TTS）朗读阶段生效的纠音与过滤规则（全局在前，本书专属在后）。
final effectiveTtsPronunciationRulesProvider =
    Provider.family<List<TextCleanupRule>, int>((ref, bookId) {
  final all = ref.watch(textCleanupRulesProvider);
  return _filterEffectiveRules(all, bookId, (rule) => rule.appliesToTts);
});

/// 返回当前书籍全部已启用的规则（含正文净化与听书纠音），用于快捷面板计数展示。
final effectiveAllCleanupRulesProvider =
    Provider.family<List<TextCleanupRule>, int>((ref, bookId) {
  final all = ref.watch(textCleanupRulesProvider);
  return _filterEffectiveRules(all, bookId, (_) => true);
});
