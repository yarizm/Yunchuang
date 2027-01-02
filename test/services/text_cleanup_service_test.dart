import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/models/text_cleanup_rule.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/providers/text_cleanup_provider.dart';
import 'package:yunchuang/services/text_cleanup_service.dart';

void main() {
  group('TextCleanupService', () {
    test('支持普通替换、忽略大小写与正则捕获组', () {
      final rules = [
        const TextCleanupRule(
          id: '1',
          name: '去水印',
          pattern: 'www.example.com',
          replacement: '',
          caseSensitive: false,
        ),
        const TextCleanupRule(
          id: '2',
          name: '合并空行',
          pattern: r'\n{3,}',
          replacement: r'\n\n',
          isRegex: true,
        ),
        const TextCleanupRule(
          id: '3',
          name: '统一书名号',
          pattern: r'\[(.+?)\]',
          replacement: r'《$1》',
          isRegex: true,
        ),
      ];

      final out = TextCleanupService.apply(
        'WWW.EXAMPLE.COM\n\n\n\n请读[藏书塔]',
        rules,
      );
      expect(out, '\n\n请读《藏书塔》');
    });

    test('EPUB HTML 净化只处理标签外文本，不破坏标签与属性', () {
      const rules = [
        TextCleanupRule(
          id: 'url',
          name: '去网址',
          pattern: r'https?://[^\s<]+',
          replacement: '',
          isRegex: true,
        ),
      ];
      const html =
          '<p>正文访问 https://spam.test/ad 看更多</p><img src="https://cdn.test/a.png" />';
      final out = TextCleanupService.applyToHtml(html, rules);
      expect(
        out,
        '<p>正文访问  看更多</p><img src="https://cdn.test/a.png" />',
      );
    });

    test('无效正则校验报错且执行时安全跳过', () {
      expect(
        TextCleanupService.validatePattern('[unclosed', isRegex: true),
        isNotNull,
      );
      const broken = [
        TextCleanupRule(
          id: 'bad',
          name: '坏正则',
          pattern: '[unclosed',
          isRegex: true,
        ),
      ];
      expect(TextCleanupService.apply('原文不变', broken), '原文不变');
    });

    test('applyWithOffsetMap 在删除注释与不等长替换后精确映射回原文字符偏移', () {
      const rules = [
        TextCleanupRule(
          id: 'skip-brackets',
          name: '跳过括号注',
          pattern: r'【[^】]*】',
          replacement: '',
          isRegex: true,
          scope: TextCleanupScope.tts,
        ),
        TextCleanupRule(
          id: 'pronounce',
          name: '扩写读音',
          pattern: 'AI',
          replacement: '人工智能',
          scope: TextCleanupScope.tts,
        ),
      ];
      const raw = '【注】第一句AI。第二句。';
      final mapped = TextCleanupService.applyForTtsWithOffsetMap(raw, rules);
      expect(mapped.text, '第一句人工智能。第二句。');
      expect(mapped.spokenToRaw.length, mapped.text.length + 1);

      final secondInSpoken = mapped.text.indexOf('第二句');
      final secondInRaw = raw.indexOf('第二句');
      expect(mapped.mapOffsetToRaw(0), raw.indexOf('第一句'));
      expect(mapped.mapOffsetToRaw(secondInSpoken), secondInRaw);
      expect(mapped.mapOffsetToRaw(mapped.text.length), raw.length);
    });
  });

  group('TextCleanupRulesNotifier', () {
    test('按全局优先、本书专属在后的顺序生效并持久化', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(textCleanupRulesProvider.notifier);
      notifier.addRule(name: '全局规则', pattern: 'foo', replacement: 'bar');
      notifier.addRule(
        name: '1号书规则',
        pattern: 'bar',
        replacement: 'baz',
        bookId: 1,
      );
      notifier.addRule(
        name: '2号书规则',
        pattern: 'bar',
        replacement: 'qux',
        bookId: 2,
      );

      final forBook1 = container.read(effectiveTextCleanupRulesProvider(1));
      expect(forBook1.map((r) => r.name).toList(), ['全局规则', '1号书规则']);
      expect(TextCleanupService.apply('foo', forBook1), 'baz');

      final forBook2 = container.read(effectiveTextCleanupRulesProvider(2));
      expect(TextCleanupService.apply('foo', forBook2), 'qux');
    });

    test('正文净化与听书纠音作用域互不串扰，both 同时生效并兼容旧 JSON', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(textCleanupRulesProvider.notifier);
      notifier.addRule(
        name: '仅正文去广告',
        pattern: 'AD',
        replacement: '',
        scope: TextCleanupScope.display,
      );
      notifier.addRule(
        name: '多音字纠音',
        pattern: '长孙',
        replacement: '掌孙',
        scope: TextCleanupScope.tts,
      );
      notifier.addRule(
        name: '全阶段去水印',
        pattern: '[水印]',
        replacement: '',
        scope: TextCleanupScope.both,
      );

      final displayRules = container.read(effectiveTextCleanupRulesProvider(1));
      final ttsRules =
          container.read(effectiveTtsPronunciationRulesProvider(1));
      final allRules = container.read(effectiveAllCleanupRulesProvider(1));

      expect(displayRules.map((r) => r.name), ['仅正文去广告', '全阶段去水印']);
      expect(ttsRules.map((r) => r.name), ['多音字纠音', '全阶段去水印']);
      expect(allRules.length, 3);

      const sample = 'AD[水印]长孙无忌来了';
      expect(TextCleanupService.applyForDisplay(sample, allRules), '长孙无忌来了');
      expect(TextCleanupService.applyForTts(sample, allRules), 'AD掌孙无忌来了');

      // 缺少 scope 字段的历史规则应默认按仅正文显示解析
      final legacy = TextCleanupRule.fromJson({
        'id': 'old',
        'name': 'legacy',
        'pattern': 'a',
        'replacement': 'b',
      });
      expect(legacy.scope, TextCleanupScope.display);
      expect(legacy.appliesToDisplay, isTrue);
      expect(legacy.appliesToTts, isFalse);
    });
  });
}
