import 'package:duanju_app/follow_list.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

WatchEntry viewAt(Drama drama, int episode, double position, {int day = 1}) =>
    WatchEntry(
      drama: drama,
      episode: episode,
      position: position,
      duration: 100,
      updatedAt: DateTime(2026, 12, day),
    );

void main() {
  test('finished means reaching and completing the latest known episode', () {
    final finished = drama('done', episodes: 10);
    final atEnd = drama('half', episodes: 10);
    final updated = drama('updated', episodes: 10);
    final noTotal = drama('unknown', episodes: 0);
    final unwatched = drama('unwatched', episodes: 10);
    final all = [finished, atEnd, updated, noTotal, unwatched];
    final watch = {
      finished.id: viewAt(finished, 10, 99),
      atEnd.id: viewAt(atEnd, 10, 50),
      updated.id: viewAt(updated, 10, 100),
      noTotal.id: viewAt(noTotal, 10, 100),
    };
    final entries = groupFollowedDramas(
      all,
      stateOf: (id) => id == updated.id
          ? const FollowState(knownEpisodes: 11, readEpisodes: 10)
          : null,
      watchOf: (id) => watch[id],
    );
    Iterable<String> matching(FollowStatus status) =>
        entries.where(status.matches).map((entry) => entry.key);
    expect(matching(FollowStatus.all), all.map((item) => item.id));
    expect(matching(FollowStatus.updated), [updated.id]);
    expect(matching(FollowStatus.finished), [finished.id]);
    expect(matching(FollowStatus.unfinished), [
      atEnd.id,
      updated.id,
      noTotal.id,
      unwatched.id,
    ]);
  });

  test(
    'source, keyword and status filters intersect without changing original order',
    () {
      final sameTitle = drama('other', source: 'elsewhere', title: '天空影院');
      final matching = drama('match', title: '天空影院 第二季', episodes: 10);
      final unrelated = drama('unrelated', title: '荒野故事');
      final another = drama('another', title: '天空影院 第一季');
      final entries = groupFollowedDramas(
        [sameTitle, matching, unrelated, another],
        stateOf: (_) => const FollowState(knownEpisodes: 10, readEpisodes: 9),
        watchOf: (id) => id == matching.id ? viewAt(matching, 10, 99) : null,
      );
      final scoped = matchingFollows(
        entries,
        source: matching.source,
        query: 'tkyy',
      );
      expect(scoped.map((entry) => entry.key), [matching.id, another.id]);
      expect(
        scoped.where(FollowStatus.finished.matches).single.key,
        matching.id,
      );
      expect(
        scoped.where(FollowStatus.unfinished.matches).single.key,
        another.id,
      );
      expect(scoped.where(FollowStatus.updated.matches).length, 2);
    },
  );

  test('grouped entries use the progress of the displayed season', () {
    final first = drama('s1', title: '长安 第一季', episodes: 42);
    final second = drama('s2', title: '长安 第二季', episodes: 20);
    final state = FollowState(
      seriesCatalog: [
        SeriesSeasonEntry(id: first.id, season: 1, title: first.title),
        SeriesSeasonEntry(id: second.id, season: 2, title: second.title),
      ],
    );
    final entries = groupFollowedDramas(
      [first],
      stateOf: (id) => id == first.id ? state : null,
      watchOf: (id) => id == first.id
          ? viewAt(first, 42, 99)
          : viewAt(second, 20, 80, day: 2),
    );
    expect(entries.single.displayDrama.id, second.id);
    expect(FollowStatus.unfinished.matches(entries.single), isTrue);
  });
}
