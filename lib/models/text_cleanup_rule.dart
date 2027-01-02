/// 文本替换规则的作用阶段。
enum TextCleanupScope {
  /// 仅作用于阅读页正文显示（默认，兼容既有规则）。
  display('display', '仅正文显示'),

  /// 仅作用于听书（TTS）发音预处理，不改正文显示，不影响高亮偏移。
  tts('tts', '仅听书纠音'),

  /// 同时作用于正文显示与听书发音。
  both('both', '正文与听书');

  final String storageValue;
  final String label;

  const TextCleanupScope(this.storageValue, this.label);

  bool get appliesToDisplay =>
      this == TextCleanupScope.display || this == TextCleanupScope.both;

  bool get appliesToTts =>
      this == TextCleanupScope.tts || this == TextCleanupScope.both;

  static TextCleanupScope fromStorage(String? raw) {
    return TextCleanupScope.values.firstWhere(
      (value) => value.storageValue == raw,
      orElse: () => TextCleanupScope.display,
    );
  }
}

/// 阅读器文本净化 / 正则替换与听书纠音规则。
///
/// [bookId] 为 `null` 时对所有书籍全局生效；非空时仅对指定书籍生效。
/// [scope] 控制规则仅影响正文显示、仅影响听书发音，或两者同时生效。
/// 规则不破坏数据库中的原始正文。
class TextCleanupRule {
  final String id;
  final String name;
  final String pattern;
  final String replacement;
  final bool isRegex;
  final bool caseSensitive;
  final bool enabled;
  final int? bookId;
  final TextCleanupScope scope;

  const TextCleanupRule({
    required this.id,
    required this.name,
    required this.pattern,
    this.replacement = '',
    this.isRegex = false,
    this.caseSensitive = true,
    this.enabled = true,
    this.bookId,
    this.scope = TextCleanupScope.display,
  });

  bool get isGlobal => bookId == null;

  bool get appliesToDisplay => scope.appliesToDisplay;

  bool get appliesToTts => scope.appliesToTts;

  bool appliesToBook(int targetBookId) =>
      enabled && (bookId == null || bookId == targetBookId);

  TextCleanupRule copyWith({
    String? id,
    String? name,
    String? pattern,
    String? replacement,
    bool? isRegex,
    bool? caseSensitive,
    bool? enabled,
    int? bookId,
    bool clearBookId = false,
    TextCleanupScope? scope,
  }) {
    return TextCleanupRule(
      id: id ?? this.id,
      name: name ?? this.name,
      pattern: pattern ?? this.pattern,
      replacement: replacement ?? this.replacement,
      isRegex: isRegex ?? this.isRegex,
      caseSensitive: caseSensitive ?? this.caseSensitive,
      enabled: enabled ?? this.enabled,
      bookId: clearBookId ? null : (bookId ?? this.bookId),
      scope: scope ?? this.scope,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pattern': pattern,
        'replacement': replacement,
        'isRegex': isRegex,
        'caseSensitive': caseSensitive,
        'enabled': enabled,
        if (bookId != null) 'bookId': bookId,
        if (scope != TextCleanupScope.display) 'scope': scope.storageValue,
      };

  factory TextCleanupRule.fromJson(Map<String, dynamic> json) {
    final rawBookId = json['bookId'];
    return TextCleanupRule(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      pattern: json['pattern'] as String? ?? '',
      replacement: json['replacement'] as String? ?? '',
      isRegex: json['isRegex'] as bool? ?? false,
      caseSensitive: json['caseSensitive'] as bool? ?? true,
      enabled: json['enabled'] as bool? ?? true,
      bookId: rawBookId is int
          ? rawBookId
          : (rawBookId is num ? rawBookId.toInt() : null),
      scope: TextCleanupScope.fromStorage(json['scope'] as String?),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TextCleanupRule &&
          other.id == id &&
          other.name == name &&
          other.pattern == pattern &&
          other.replacement == replacement &&
          other.isRegex == isRegex &&
          other.caseSensitive == caseSensitive &&
          other.enabled == enabled &&
          other.bookId == bookId &&
          other.scope == scope;

  @override
  int get hashCode => Object.hash(
        id,
        name,
        pattern,
        replacement,
        isRegex,
        caseSensitive,
        enabled,
        bookId,
        scope,
      );
}
