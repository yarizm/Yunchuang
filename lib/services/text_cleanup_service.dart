import 'dart:convert';

import '../models/text_cleanup_rule.dart';

/// 文本净化规则执行器与常用模板。
class TextCleanupService {
  const TextCleanupService._();

  /// 一键添加的内置规则模板（默认不强行开启，按需添加）。
  static const List<TextCleanupRule> presetTemplates = [
    TextCleanupRule(
      id: 'preset-collapse-blank-lines',
      name: '合并连续多余空行',
      pattern: r'\n{3,}',
      replacement: '\n\n',
      isRegex: true,
    ),
    TextCleanupRule(
      id: 'preset-trim-trailing-spaces',
      name: '去除行尾多余空白',
      pattern: r'[ \t]+$',
      replacement: '',
      isRegex: true,
    ),
    TextCleanupRule(
      id: 'preset-normalize-ellipsis',
      name: '半角省略号转中文省略号',
      pattern: r'\.{3,}',
      replacement: '……',
      isRegex: true,
    ),
    TextCleanupRule(
      id: 'preset-remove-web-url',
      name: '去除常见网址水印',
      pattern: r'(?:https?://|www\.)[A-Za-z0-9._~:/?#\[\]@!$&()*+,;=%-]+',
      replacement: '',
      isRegex: true,
      caseSensitive: false,
      scope: TextCleanupScope.both,
    ),
    TextCleanupRule(
      id: 'preset-tts-skip-brackets',
      name: '听书跳过【】括号注释',
      pattern: r'【[^】]*】',
      replacement: '',
      isRegex: true,
      scope: TextCleanupScope.tts,
    ),
    TextCleanupRule(
      id: 'preset-tts-skip-author-notes',
      name: '听书跳过（注：…）旁白',
      pattern: r'[（(]\s*(?:注|译注|作者有话说)[：:][^）)]*[）)]',
      replacement: '',
      isRegex: true,
      scope: TextCleanupScope.tts,
    ),
  ];

  /// 校验规则合法性；合法返回 `null`，不合法返回可读错误提示。
  static String? validatePattern(String pattern, {required bool isRegex}) {
    if (pattern.isEmpty) {
      return '匹配内容不能为空';
    }
    if (isRegex) {
      try {
        RegExp(pattern, multiLine: true);
      } on FormatException catch (e) {
        return '正则表达式无效：${e.message}';
      }
    }
    return null;
  }

  /// 对纯文本顺序应用 [rules]。无效正则会被静默跳过，避免破坏阅读体验。
  static String apply(String text, List<TextCleanupRule> rules) {
    if (text.isEmpty || rules.isEmpty) return text;
    var result = text;
    for (final rule in rules) {
      if (!rule.enabled || rule.pattern.isEmpty) continue;
      result = _applySingle(result, rule);
    }
    return result;
  }

  /// 仅应用作用于正文显示的规则。
  static String applyForDisplay(String text, List<TextCleanupRule> rules) {
    if (text.isEmpty || rules.isEmpty) return text;
    final displayRules = [
      for (final rule in rules)
        if (rule.enabled && rule.appliesToDisplay) rule,
    ];
    return apply(text, displayRules);
  }

  /// 仅应用作用于听书发音预处理的规则。
  static String applyForTts(String text, List<TextCleanupRule> rules) {
    if (text.isEmpty || rules.isEmpty) return text;
    final ttsRules = [
      for (final rule in rules)
        if (rule.enabled && rule.appliesToTts) rule,
    ];
    return apply(text, ttsRules);
  }

  /// 对 EPUB HTML 内容仅在标签外的文本节点上应用净化规则，保护 `<tag ...>` 属性与结构。
  static String applyToHtml(String html, List<TextCleanupRule> rules) {
    if (html.isEmpty || rules.isEmpty) return html;
    final active = [
      for (final rule in rules)
        if (rule.enabled && rule.pattern.isNotEmpty) rule,
    ];
    if (active.isEmpty) return html;

    final buffer = StringBuffer();
    var cursor = 0;
    final tagPattern = RegExp(r'<[^>]+>');
    for (final match in tagPattern.allMatches(html)) {
      if (match.start > cursor) {
        buffer.write(apply(html.substring(cursor, match.start), active));
      }
      buffer.write(match.group(0));
      cursor = match.end;
    }
    if (cursor < html.length) {
      buffer.write(apply(html.substring(cursor), active));
    }
    return buffer.toString();
  }

  /// 对 EPUB HTML 仅应用作用于正文显示的规则。
  static String applyToHtmlForDisplay(
    String html,
    List<TextCleanupRule> rules,
  ) {
    if (html.isEmpty || rules.isEmpty) return html;
    final displayRules = [
      for (final rule in rules)
        if (rule.enabled && rule.appliesToDisplay) rule,
    ];
    return applyToHtml(html, displayRules);
  }

  static String _applySingle(String text, TextCleanupRule rule) {
    if (rule.isRegex) {
      try {
        final regex = RegExp(
          rule.pattern,
          caseSensitive: rule.caseSensitive,
          multiLine: true,
        );
        return text.replaceAllMapped(regex, (match) {
          return _expandBackreferences(rule.replacement, match);
        });
      } on FormatException {
        return text;
      }
    }
    if (rule.caseSensitive) {
      return text.replaceAll(rule.pattern, rule.replacement);
    }
    final literalRegex = RegExp(
      RegExp.escape(rule.pattern),
      caseSensitive: false,
    );
    return text.replaceAll(literalRegex, rule.replacement);
  }

  /// 支持正则替换里的 `$0`–`$9` 捕获组引用与 `\n` / `\t` 常用转义。
  static String _expandBackreferences(String replacement, Match match) {
    final unescaped = replacement
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\t', '\t');
    if (!unescaped.contains(r'$')) return unescaped;
    return unescaped.replaceAllMapped(RegExp(r'\$(\d+)'), (ref) {
      final groupIndex = int.tryParse(ref.group(1) ?? '');
      if (groupIndex == null || groupIndex > match.groupCount) {
        return ref.group(0)!;
      }
      return match.group(groupIndex) ?? '';
    });
  }

  static List<TextCleanupRule> decodeList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final rules = <TextCleanupRule>[];
      for (final item in decoded) {
        if (item is Map) {
          final rule = TextCleanupRule.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (rule.id.isNotEmpty && rule.pattern.isNotEmpty) {
            rules.add(rule);
          }
        }
      }
      return rules;
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<TextCleanupRule> rules) =>
      jsonEncode([for (final rule in rules) rule.toJson()]);
}
