import 'dart:async';

import 'package:duanju_app/cross_source_search.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_health.dart';
import 'package:flutter_test/flutter_test.dart';

SourceHealth result(
  String id,
  SourceHealthStatus status,
  int latency, [
  int timestamp = 10,
]) => SourceHealth(
  id: id,
  status: status,
  latencyMs: latency,
  checkedAt: DateTime.fromMillisecondsSinceEpoch(timestamp),
);

void main() {
  test(
    'shares one in-flight check per source and does not overwrite newer observations',
    () async {
      final pending = Completer<List<SourceHealth>>();
      final requests = <List<String>>[];
      final registry = SourceHealthRegistry((ids) async {
        requests.add(ids);
        if (requests.length == 1) return pending.future;
        return [result('a', SourceHealthStatus.slow, 2000, 9)];
      });
      addTearDown(registry.dispose);
      var notifications = 0;
      registry.addListener(() => notifications++);
      final running = registry.check(['a', 'a']);
      expect(registry.isChecking('a'), isTrue);
      await registry.check(['a']);
      expect(requests, [
        ['a'],
      ]);
      pending.complete([
        result('a', SourceHealthStatus.healthy, 55),
        result('outside', SourceHealthStatus.healthy, 10),
      ]);
      await running;
      expect(notifications, 2);
      expect(registry.isChecking('a'), isFalse);
      expect(registry['outside'], isNull);
      await registry.check(['a']);
      expect(registry['a']?.latencyMs, 55);
    },
  );

  test('clears checking state after a failed probe request', () async {
    final registry = SourceHealthRegistry(
      (_) async => throw StateError('offline'),
    );
    addTearDown(registry.dispose);
    await expectLater(registry.check(['a']), throwsStateError);
    expect(registry.isChecking('a'), isFalse);
    expect(registry['a'], isNull);
  });

  test(
    'orders eligible cross-source targets by pin, health and configured order',
    () async {
      final registry = SourceHealthRegistry(
        (_) async => [
          result('fast', SourceHealthStatus.healthy, 24),
          result('healthy', SourceHealthStatus.healthy, 84),
          result('pinned', SourceHealthStatus.slow, 1800),
          result('blocked', SourceHealthStatus.blocked, 10),
        ],
      );
      addTearDown(registry.dispose);
      await registry.check(['fast', 'healthy', 'pinned', 'blocked']);
      final sources = [
        const SourceSite('origin', 'Origin', ''),
        const SourceSite('unknown', 'Unknown', ''),
        const SourceSite('healthy', 'Healthy', ''),
        const SourceSite('fast', 'Fast', ''),
        const SourceSite('blocked', 'Blocked', ''),
        const SourceSite('pinned', 'Pinned', ''),
        const SourceSite('unavailable', 'Unavailable', '', available: false),
        const SourceSite('adult', 'Restricted', '', adult: true),
        for (var i = 0; i < 8; i++) SourceSite('extra$i', 'Extra $i', ''),
      ];
      final targets = crossSourceTargets(
        sources,
        origin: 'origin',
        pinned: {'pinned'},
        health: registry,
      );
      expect(targets.take(5).map((site) => site.id), [
        'pinned',
        'fast',
        'healthy',
        'unknown',
        'extra0',
      ]);
      expect(targets.take(automaticCrossSourceLimit), hasLength(8));
      expect(targets.last.id, 'blocked');
      expect(
        targets.map((site) => site.id),
        isNot(contains(anyOf('origin', 'adult', 'unavailable'))),
      );
      expect(registry.compare('fast', 'healthy'), lessThan(0));
    },
  );

  test(
    'cross-source matching rejects near titles and picks the most complete hit per site',
    () {
      Drama drama(String id, String title, int episodes) => Drama(
        id: 'test:$id',
        source: 'test',
        title: title,
        episodes: episodes,
      );
      final matches = crossSourceMatches('ＡＢＣ·归来 HD', [
        drama('short', 'ABC归来', 10),
        drama('full', 'ABC 归来（完整版）', 24),
        drama('wrong', 'ABC 归来 2', 100),
      ]);
      expect(matches.single.id, 'test:full');
    },
  );
}
