import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/source_organization.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'installed modules match text, hosts, groups and both forms of pinyin',
    () {
      const module = SourceModule(
        id: 'hongguo-video',
        name: '红果',
        description: 'Popular 短剧',
        hosts: ['api.hongguo.example'],
      );
      for (final query in [
        '红果',
        'VIDEO',
        '短剧',
        'popular',
        'API.hongguo',
        '主力',
        '  HG  ',
        'hong guo',
        'ｈｇ',
        '',
      ]) {
        expect(
          matchesModuleQuery(module, query, customGroup: '主力'),
          isTrue,
          reason: query,
        );
      }
      expect(matchesModuleQuery(module, '无关'), isFalse);
    },
  );

  test('repository and picker searches share pinyin and literal matching', () {
    const entry = ModuleIndexEntry(
      id: 'cinema',
      name: '天空影院',
      version: '1.0.0',
      description: '影视资源',
      repo: 'cinema-modules',
    );
    expect(matchesModuleIndexQuery(entry, 'tkyy'), isTrue);
    expect(matchesModuleIndexQuery(entry, 'tian kong ying yuan'), isTrue);
    expect(matchesModuleIndexQuery(entry, '影视'), isTrue);
    expect(matchesModuleIndexQuery(entry, '模块'), isFalse);
    final keywords = sourceSearchKeywords(entry.name, [entry.id, '主力']);
    expect(matchesSourceKeywords(keywords, 'TKYY'), isTrue);
    expect(matchesSourceKeywords(keywords, '主力'), isTrue);
    expect(matchesSourceKeywords(keywords, '别的分组'), isFalse);
  });

  test(
    'source sections classify once and preserve the order within each group',
    () {
      final grouped = groupSourceItems(
        [
          'regular2',
          'disabled',
          'named2',
          'restricted',
          'pinned',
          'named1',
          'regular1',
        ],
        idOf: (id) => id,
        isAdult: (id) => id == 'restricted',
        pinned: {'pinned', 'disabled'},
        customGroupOf: (id) => id == 'named2' ? ' 常规站源 ' : '',
        builtInGroupOf: (id) => id == 'named1' ? '常规站源' : '',
        isEnabled: (id) => id != 'disabled',
      );
      expect(grouped.keys.map((key) => key.kind), SourceSectionKind.values);
      expect(grouped.values, [
        ['pinned'],
        ['named2', 'named1'],
        ['regular2', 'regular1'],
        ['restricted'],
        ['disabled'],
      ]);
      expect(
        grouped.keys
            .firstWhere((key) => key.kind == SourceSectionKind.named)
            .name,
        '常规站源',
      );
    },
  );
}
