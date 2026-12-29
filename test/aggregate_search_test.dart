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
  test('normalizes width, punctuation, and trailing title decorations', () {
    expect(normalizeDramaTitle('　ＡＢＣ·归来！（１０８０Ｐ）国语 完整版　'), 'abc归来');
    expect(normalizeDramaTitle('归来 HD 1080P'), '归来');
    expect(normalizeDramaTitle('The HD Club 2'), 'thehdclub2');
    expect(normalizeDramaTitle('归来：第二季'), isNot(normalizeDramaTitle('归来')));
  });

  test(
    'groups titles, retains one candidate per source, and ranks by episodes then completion',
    () {
      Drama candidate(
        String source,
        String id,
        int episodes, [
        String status = '',
        String title = '归来',
      ]) => Drama(
        id: '$source:$id',
        source: source,
        title: title,
        episodes: episodes,
        releaseStatus: status,
      );
      final grouped = groupAggregateDramas(
        [
          candidate('current', 'short', 12),
          candidate('current', 'long', 48, 'ongoing', '归来 HD'),
          candidate('other', 'complete', 48, 'finished', '归来（完整版）'),
          candidate('adult', 'slower', 48, 'finished'),
          candidate('other', 'unrelated', 55, '', '归来第二季'),
        ],
        pinned: {'current', 'adult'},
        compareHealth: (a, b) =>
            (a == 'other' ? 0 : 1).compareTo(b == 'other' ? 0 : 1),
      );
      expect(grouped, hasLength(2));
      final group = grouped.first;
      expect(group.sourceCount, 3);
      expect(group.maxEpisodes, 48);
      expect(group.bestDrama.id, 'other:complete');
      expect(group.candidates.map((d) => d.id), [
        'other:complete',
        'adult:slower',
        'current:long',
      ]);
    },
  );

  test(
    'pagination keeps prior matches, visits only open sources, and retries the failed page',
    () async {
      final snapshots = <AggregateSearchProgress>[];
      final requested = <(String, int)>[];
      var failPage = true;
      final search = AggregateSearch(
        load: (site, _, _) async =>
            CatalogPage([item(site.id)], hasMore: site.id == current.id),
        loadPage: (site, _, page, _) async {
          requested.add((site.id, page));
          if (page == 2 && failPage) throw StateError('temporary');
          return CatalogPage([
            item(site.id, 'a', '更新'),
            item(site.id, 'p$page'),
          ], hasMore: page == 2);
        },
      );
      await search.start('剧', [current, other], onProgress: snapshots.add);
      expect(snapshots.last.hasMore, isTrue);
      await search.loadMore();
      expect(snapshots.last.failedSources, 1);
      expect(snapshots.last.totalResults, 2);
      failPage = false;
      await search.retryFailed();
      expect(snapshots.last.resultsFor(current.id).first.description, '更新');
      expect(snapshots.last.totalResults, 3);
      await search.loadMore();
      expect(requested, [('current', 2), ('current', 2), ('current', 3)]);
      expect(snapshots.last.totalResults, 4);
      expect(snapshots.last.hasMore, isFalse);
      expect(snapshots.any((progress) => progress.loadingMore), isTrue);
    },
  );

  test(
    'mixed first-page and pagination retries count only unfinished sources',
    () async {
      var initialFailed = true;
      var pageFailed = true;
      final snapshots = <AggregateSearchProgress>[];
      final search = AggregateSearch(
        load: (site, _, _) async {
          if (site.id == current.id && initialFailed) {
            throw StateError('initial');
          }
          return CatalogPage([item(site.id)], hasMore: site.id == other.id);
        },
        loadPage: (site, _, page, _) async {
          if (pageFailed) throw StateError('page');
          return CatalogPage([item(site.id, 'page$page')], page: page);
        },
      );
      await search.start('query', [current, other], onProgress: snapshots.add);
      await search.loadMore();
      expect(snapshots.last.failedSources, 2);
      expect(snapshots.last.searchedSources, 2);
      initialFailed = pageFailed = false;
      final before = snapshots.length;
      await search.retryFailed();
      expect(snapshots[before].searchedSources, 1);
      expect(snapshots[before].loadingMore, isTrue);
      expect(snapshots.last.failedSources, 0);
      expect(snapshots.last.searchedSources, 2);
      expect(snapshots.last.totalResults, 3);
      expect(
        snapshots.every((progress) => progress.searchedSources <= 2),
        isTrue,
      );
    },
  );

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
    'replacement starts immediately without waiting for a cancelled request',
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
      expect(calls, ['旧词:current', '新词:other']);
      pending.complete(CatalogPage([item('other')]));
      await after;
      expect(fresh.last.matches.keys, ['other']);
      final updates = fresh.length;
      stale.complete(CatalogPage([item('current')]));
      await tick();
      expect(old.length, 1);
      expect(fresh.length, updates);
      expect(calls, ['旧词:current', '新词:other']);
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
