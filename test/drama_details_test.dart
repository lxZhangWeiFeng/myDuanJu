import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/drama_details.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

DramaDetails _open(FakeRepository repository, LocalStore store, Drama drama) {
  final details = DramaDetails(repository, store, drama);
  addTearDown(details.dispose);
  return details;
}

class _DeferredDetailsRepository extends FakeRepository {
  final pending = <String, Completer<DramaDetail>>{};

  @override
  Future<DramaDetail> detail(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async {
    final completer = Completer<DramaDetail>();
    pending[scope] = completer;
    try {
      return await completer.future;
    } finally {
      if (identical(pending[scope], completer)) pending.remove(scope);
    }
  }

  @override
  Future<void> cancelDetail({String scope = ''}) async {
    pending[scope]?.completeError(AppFailure('请求已取消'));
    await super.cancelDetail(scope: scope);
  }
}

void main() {
  final first = drama('a', title: '剧甲');

  test('loads episodes and opens the group of the resume episode', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(
        Drama(id: first.id, source: first.source, title: '剧甲', tags: ['甜宠']),
      );
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 35));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.loading, isFalse);
    expect(details.drama.tags, ['甜宠']);
    expect(details.episodes, hasLength(80));
    expect(details.groupCount, 3);
    expect(details.group, 1);
    expect(details.groupLabel(2), '61-80');
    expect(details.groupEpisodes.first.number, 31);
    expect(details.currentIndex, 34);
    expect(details.resumeIndex, 34);

    details.selectGroup(2);
    expect(details.groupEpisodes.map((episode) => episode.number).last, 80);
  });

  test('reverse order maps groups and preserves episode indices', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 263);
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 245));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.groupCount, 9);
    expect(details.groupAt(0, reversed: false), 0);
    expect(details.groupAt(0, reversed: true), 8);
    for (final reversed in [false, true]) {
      for (var group = 0; group < details.groupCount; group++) {
        final page = details.pageOf(group, reversed: reversed);
        expect(details.groupAt(page, reversed: reversed), group);
      }
    }
    expect(details.episodeIndicesIn(0), List.generate(30, (i) => i));
    final last = details.groupAt(0, reversed: true);
    final indices = details.episodeIndicesIn(last, reversed: true);
    expect(indices, List.generate(23, (i) => 262 - i));
    expect(details.episodes[indices.first].number, 263);
    expect(details.episodes[indices.last].number, 241);
    expect(details.episodeIndicesIn(last), indices.reversed);
    expect(details.currentIndex, 244);
    expect(indices, contains(details.currentIndex));
    expect(details.episodeIndicesIn(-1), isEmpty);
    expect(details.episodeIndicesIn(details.groupCount), isEmpty);
  });

  test('a finished episode resumes from the next one', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 10);
    final store = await openStore();
    await store.saveWatch(watching(first, episode: 4, position: 100));
    final details = _open(repository, store, first);
    await pumpEventQueue();

    expect(details.currentIndex, 3);
    expect(details.resumeIndex, 4);
    expect(details.groupCount, 1);
  });

  test('failures keep the drama and can be retried', () async {
    final repository = FakeRepository()..detailFailure = '站源超时';
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(details.error, contains('站源超时'));
    expect(details.drama.title, '剧甲');
    expect(details.episodes, isEmpty);

    repository
      ..detailFailure = ''
      ..details[first.id] = dramaDetail(first, count: 3);
    await details.load();
    expect(details.error, isNull);
    expect(details.episodes, hasLength(3));
  });

  test('detail loads before seasons and indexes are reused', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 80)
      ..seasonLists[first.id] = [DramaSeason(number: 1, drama: first)];
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    expect(repository.detailOrder, ['detail', 'seasons']);
    expect(details.currentIndex, isNull);
    expect(details.namedEpisodes, isFalse);
  });

  test('forced refresh reloads an already populated seasons list', () async {
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first)
      ..seasonLists[first.id] = [DramaSeason(number: 1, drama: first)];
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();
    expect(details.seasons.single.drama.id, first.id);

    repository.seasonLists[first.id] = [
      DramaSeason(number: 1, drama: first),
      DramaSeason(number: 2, drama: drama('b')),
    ];
    await details.load(force: true);
    await pumpEventQueue();
    expect(repository.detailForces, [false, true]);
    expect(repository.seasonForces, [false, true]);
    expect(details.seasons, hasLength(2));
  });

  test('disposing old details does not cancel the new pending read', () async {
    final second = drama('b', title: '剧乙');
    final repository = _DeferredDetailsRepository();
    final store = await openStore();
    final oldDetails = _open(repository, store, first);
    final oldScope = repository.pending.keys.single;
    final newDetails = _open(repository, store, second);
    final newScope = repository.pending.keys.last;
    expect(newScope, isNot(oldScope));

    oldDetails.dispose();
    await pumpEventQueue();
    expect(repository.detailCancelScopes, [oldScope]);
    expect(repository.pending.keys, [newScope]);
    expect(newDetails.loading, isTrue);

    repository.pending[newScope]!.complete(dramaDetail(second, count: 2));
    await pumpEventQueue();
    expect(newDetails.error, isNull);
    expect(newDetails.episodes, hasLength(2));
    expect(repository.seasonScopes, [newScope]);
  });

  test('season changes and disposal cancel pending detail reads', () async {
    final second = drama('b', title: '剧乙');
    final repository = FakeRepository()
      ..details[first.id] = dramaDetail(first, count: 3)
      ..details[second.id] = dramaDetail(second, count: 2)
      ..seasonLists[first.id] = [
        DramaSeason(number: 1, drama: first),
        DramaSeason(number: 2, drama: second),
      ];
    final details = _open(repository, await openStore(), first);
    await pumpEventQueue();

    await details.selectSeason(repository.seasonLists[first.id]!.last);
    expect(repository.detailCancels, 1);
    details.dispose();
    expect(repository.detailCancels, 2);
  });

  test('sources outside the profile are never requested', () async {
    final repository = FakeRepository();
    final store = await openStore(viewerPreferences);
    final details = _open(repository, store, drama('x', source: 'dsd'));
    await pumpEventQueue();

    expect(details.allowed, isFalse);
    expect(repository.detailRequests, 0);
  });

  test(
    'loading newly added seasons in details updates catalog without creating unread notices',
    () async {
      final s1 = drama('s1', title: '长歌 第一季', episodes: 60);
      final s2 = drama('s2', title: '长歌 第二季', episodes: 50);
      final s3 = drama('s3', title: '长歌 第三季', episodes: 40);
      final store = await openStore();
      await store.toggleFavorite(s1);
      await store.observeFollowSeasons(s1.id, [
        DramaSeason(number: 1, drama: s1),
        DramaSeason(number: 2, drama: s2),
      ], baseline: true);

      final repository = FakeRepository()
        ..details[s1.id] = dramaDetail(s1, count: 60)
        ..seasonLists[s1.id] = [
          DramaSeason(number: 1, drama: s1),
          DramaSeason(number: 2, drama: s2),
          DramaSeason(number: 3, drama: s3),
        ];
      _open(repository, store, s1);
      await pumpEventQueue();

      final state = store.following(s1.id)!;
      expect(state.seriesCatalog.length, 3);
      expect(state.hasUpdates, isFalse);
      expect(state.seriesSeasons[s3.id]?.read, isTrue);
    },
  );
}
