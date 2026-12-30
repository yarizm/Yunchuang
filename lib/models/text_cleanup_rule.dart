/// 阅读器文本净化 / 正则替换规则。
///
/// [bookId] 为 `null` 时对所有书籍全局生效；非空时仅对指定书籍生效。
/// 规则仅作用于阅读与朗读时的展示文本，不破坏数据库中的原始正文。
class TextCleanupRule {
  final String id;
  final String name;
  final String pattern;
  final String replacement;
  final bool isRegex;
  final bool caseSensitive;
  final bool enabled;
  final int? bookId;

  const TextCleanupRule({
    required this.id,
    required this.name,
    required this.pattern,
    this.replacement = '',
    this.isRegex = false,
    this.caseSensitive = true,
    this.enabled = true,
    this.bookId,
  });

  bool get isGlobal => bookId == null;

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
          other.bookId == bookId;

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
      );
}
