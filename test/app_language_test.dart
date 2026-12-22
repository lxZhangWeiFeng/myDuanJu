import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/app_language_en.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => applyLanguage('zh'));

  test('chinese keeps the source text and fills arguments', () {
    applyLanguage('zh');
    expect(tr('第 {0} 集', [3]), '第 3 集');
    expect(appLocale.languageCode, 'zh');
  });

  test('english translates known text and falls back to the source', () {
    applyLanguage('en');
    expect(tr('第 {0} 集', [3]), 'Episode 3');
    expect(
      tr('看到第 {0} 集 / 共 {1} 集', [2, 10]),
      'Watched to ep. 2 / 10 episodes',
    );
    expect(tr('来自站源的分类'), '来自站源的分类');
    expect(['a', 'b'].join(tr('、')), 'a, b');
    expect(['a', 'b'].join(tr('；')), 'a; b');
    expect(appLocale.languageCode, 'en');
  });

  test('switching reports whether the language changed', () {
    applyLanguage('zh');
    expect(languageSetting, 'zh');
    expect(applyLanguage('en'), isTrue);
    expect(languageSetting, 'en');
    expect(applyLanguage('en'), isFalse);
    expect(applyLanguage('zh'), isTrue);
    expect(languageSetting, 'zh');
  });

  test('placeholder substitution does not re-expand argument text', () {
    applyLanguage('en');
    expect(
      tr('{0} 集未能导出：{1}', ['{1}', 'disk full']),
      '{1} episodes couldn\'t be exported: disk full',
    );
  });

  test('english fallback episode title is not treated as a named episode', () {
    applyLanguage('en');
    final episode = Episode(const {'id': '1', 'currentEpisode': 3}, 3);
    expect(episode.title, 'Ep. 3');
    expect(episode.named, isFalse);
    expect(episode.label, 'Episode 3');
  });

  test(
    'aggregate status preserves both progress counts and translates filters',
    () {
      applyLanguage('en');
      expect(
        tr('正在搜索 {0}/{1} 个站源…', [3, 5]),
        'Searching sources: 3 of 5 complete…',
      );
      expect(
        tr('在 {0} 个站源中找到 {1} 个结果', [2, 12]),
        'Found 12 results across 2 sources',
      );
      expect(tr('全部站源 ({0})', [5]), 'All sources (5)');
      expect(tr('近 7 天'), 'Last 7 days');
      expect(tr('未看完'), 'Not finished');
    },
  );

  test('repository labels and probe results have English translations', () {
    applyLanguage('en');
    expect(tr('管理订阅源'), 'Manage repositories');
    expect(tr('来源：{0}', ['Fixture']), 'Repository: Fixture');
    expect(tr('检测到 {0} 个可用模块', [4]), 'Found 4 available modules');
  });

  test('english texts keep every placeholder they use', () {
    final placeholder = RegExp(r'\{\d+\}');
    for (final MapEntry(:key, :value) in englishTexts.entries) {
      final source = placeholder.allMatches(key).map((m) => m[0]).toSet();
      final target = placeholder.allMatches(value).map((m) => m[0]).toSet();
      expect(source.containsAll(target), isTrue, reason: key);
    }
  });
}
