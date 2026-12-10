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
