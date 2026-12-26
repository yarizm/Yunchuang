/// Utility functions for handling fonts across different platforms
class FontUtils {
  static const customFamilyPrefix = 'custom:';

  static bool isCustomFont(String? fontFamily) =>
      fontFamily != null && fontFamily.startsWith(customFamilyPrefix);

  static String displayName(String? fontFamily) {
    if (fontFamily == null || fontFamily.isEmpty) return '系统默认';
    switch (fontFamily) {
      case 'serif':
        return '衬线';
      case 'sans-serif':
        return '无衬线';
      case 'monospace':
        return '等宽';
      default:
        if (fontFamily.startsWith(customFamilyPrefix)) {
          final stripped = fontFamily.substring(customFamilyPrefix.length);
          return stripped.isEmpty ? '自定义字体' : stripped;
        }
        return fontFamily;
    }
  }

  static String? resolveFontFamily(String? fontFamily) {
    if (fontFamily == null || fontFamily.isEmpty) return null;
    switch (fontFamily) {
      case 'serif':
        return 'serif';
      case 'sans-serif':
        return 'sans-serif';
      case 'monospace':
        return 'monospace';
      default:
        return fontFamily;
    }
  }

  /// Resolves CSS generic font family names to platform-specific fallback lists
  static List<String>? resolveFontFamilyFallback(String? fontFamily) {
    if (fontFamily == null || fontFamily.isEmpty) return null;
    switch (fontFamily) {
      case 'serif':
        return ['Noto Serif CJK SC', 'Noto Serif', 'STSong', 'SimSun'];
      case 'sans-serif':
        return ['Noto Sans CJK SC', 'Microsoft YaHei', 'Roboto'];
      case 'monospace':
        return ['Noto Sans Mono CJK SC', 'Consolas', 'Courier New'];
      default:
        if (isCustomFont(fontFamily)) {
          return [
            'Noto Serif CJK SC',
            'Noto Sans CJK SC',
            'Microsoft YaHei',
            'Roboto',
          ];
        }
        return null;
    }
  }
}
