import 'dart:async';

import 'package:duanju_app/aggregate_search.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

const current = SourceSite('current', '当前源', '');
const other = SourceSite('other', '其他源', '');
const adult = SourceSite('adult', '限制级源', '', adult: true);
const unavailable = SourceSite('disabled', '停用源', '', available: false);

Drama item(String source, [String id = 'a', String description = '']) => Drama(
  id: '$source:$id',
  source: source,
  title: '同名剧',
  description: description,
);

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'protects regular scopes and intersects pins with authorized sources',
    () {
      final allowed = [other, adult, current, unavailable];
      expect(aggregateSearchSources(allowed, currentId: current.id), [
        current,
        other,
      ]);
      expect(aggregateSearchSources(allowed, currentId: adult.id), [
        adult,
        other,
        current,
      ]);
      expect(aggregateSearchSources([other, current], currentId: adult.id), [
        other,
        current,
      ]);
      expect(
        aggregateSearchSources(
          allowed,
          currentId: current.id,
          onlyPinned: {'other', 'adult', 'disabled', 'missing'},
        ),
        [other],
      );
    },
  );

  test(
    'streams results in configured source order with at most four requests in flight',
    () async {
      final sites = [
        current,
        other,
        for (var n = 2; n < 6; n++) SourceSite('site$n', '站源$n', ''),
      ];
      final pending = <String, Completer<CatalogPage>>{};
      final starts = <String>[];
      final snapshots = <AggregateSearchProgress>[];
      final search = AggregateSearch(
        load: (site, query, timeout) {
          expect(query, '同名剧');
          expect(timeout, const Duration(seconds: 12));
          starts.add(site.id);
          return (pending[site.id] = Completer<CatalogPage>()).future;
        },
      );
      final done = search.start('同名剧', sites, onProgress: snapshots.add);
      expect(starts, ['current', 'other', 'site2', 'site3']);
      pending['site3']!.complete(CatalogPage([item('site3')]));
      await tick();
      final partial = snapshots.last;
      expect(partial.searchedSources, 1);
      expect(partial.resultsFor('').map((d) => d.id), ['site3:a']);
      expect(starts.last, 'site4');
      pending['current']!.complete(
        CatalogPage([
          item('current'),
          item('current', 'a', '补充简介'),
          item('other'),
          const Drama(id: 'other:b', source: 'current', title: '错误来源'),
        ]),
      );
      await tick();
      expect(starts.last, 'site5');
      expect(partial.matches.keys, ['site3']);
      for (final site in ['other', 'site2', 'site4', 'site5']) {
        pending[site]!.complete(CatalogPage([if (site == 'other') item(site)]));
      }
      await done;
      final result = snapshots.last;
      expect(result.complete, isTrue);
      expect(result.totalSources, 6);
      expect(result.failedSources, 0);
      expect(result.totalResults, 3);
      expect(result.resultsFor('').map((d) => d.id), [
        'current:a',
        'other:a',
        'site3:a',
      ]);
      expect(result.resultsFor('current').single.description, '补充简介');
      expect(result.resultsFor('missing'), isEmpty);
    },
  );

  test(
    'an exception, a warning and a timeout do not block later sources',
    () async {
      final hanging = Completer<CatalogPage>();
      final stages = <AggregateSearchProgress>[];
      final sites = [current, other, adult, const SourceSite('last', '最后', '')];
      final search = AggregateSearch(
        maxConcurrent: 1,
        sourceTimeout: const Duration(milliseconds: 25),
        load: (site, _, _) => switch (site.id) {
          'current' => throw StateError('网络错误'),
          'other' => hanging.future,
          'adult' => Future.value(
            CatalogPage([item('adult')], warning: '部分命中'),
          ),
          _ => Future.value(CatalogPage([item('last')])),
        },
      );
      await search.start('剧', sites, onProgress: stages.add);
      expect(stages.last.failedSources, 3);
      expect(stages.last.matches.keys, ['adult', 'last']);
      final count = stages.length;
      hanging.complete(CatalogPage([item('other')]));
      await tick();
      expect(stages.length, count);
    },
  );

  test(
    'replacement skips queued work and ignores old answers without exceeding the pool',
    () async {
      final stale = Completer<CatalogPage>();
      final pending = Completer<CatalogPage>();
      final calls = <String>[];
      final old = <AggregateSearchProgress>[];
      final fresh = <AggregateSearchProgress>[];
      final search = AggregateSearch(
        maxConcurrent: 1,
        load: (site, query, _) {
          calls.add([query, site.id].join(':'));
          return query == '旧词' ? stale.future : pending.future;
        },
      );
      final before = search.start('旧词', [current, other], onProgress: old.add);
      final after = search.start('新词', [other], onProgress: fresh.add);
      await before;
      expect(calls, ['旧词:current']);
      stale.complete(CatalogPage([item('current')]));
      await tick();
      expect(old.length, 1);
      expect(calls, ['旧词:current', '新词:other']);
      pending.complete(CatalogPage([item('other')]));
      await after;
      expect(fresh.last.matches.keys, ['other']);
    },
  );

  test(
    'retry visits only failed sources and retains successful results',
    () async {
      final calls = <String>[];
      final progress = <AggregateSearchProgress>[];
      var failing = true;
      final search = AggregateSearch(
        load: (site, query, _) async {
          calls.add(site.id);
          if (site == other && failing) {
            return CatalogPage([item(other.id, 'partial')], warning: '部分命中');
          }
          return CatalogPage([item(site.id)]);
        },
      );
      await search.start('剧', [current, other], onProgress: progress.add);
      expect(progress.last.failedSources, 1);
      failing = false;
      final retry = search.retryFailed();
      expect(progress.last.searchedSources, 1);
      expect(progress.last.resultsFor('').map((d) => d.id), [
        'current:a',
        'other:partial',
      ]);
      await retry;
      expect(calls, ['current', 'other', 'other']);
      expect(progress.last.complete, isTrue);
      expect(progress.last.failedSources, 0);
      expect(progress.last.resultsFor('').map((d) => d.id), [
        'current:a',
        'other:a',
      ]);
      await search.retryFailed();
      expect(calls, hasLength(3));
    },
  );

  test('cancellation stops all queued work and later updates', () async {
    final pending = Completer<CatalogPage>();
    final calls = <String>[];
    final snapshots = <AggregateSearchProgress>[];
    final search = AggregateSearch(
      maxConcurrent: 1,
      load: (site, _, _) {
        calls.add(site.id);
        return pending.future;
      },
    );
    final run = search.start('剧', [current, other], onProgress: snapshots.add);
    search.cancel();
    await run;
    pending.complete(CatalogPage([item('current')]));
    await tick();
    expect(calls, ['current']);
    expect(snapshots.length, 1);
  });
}
