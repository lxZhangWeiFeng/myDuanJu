import 'package:duanju_app/models.dart';
import 'package:duanju_app/watch_history.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  test('periods split at local midnight', () {
    final now = DateTime(2026, 10, 23, 9);
    expect(WatchPeriod.of(DateTime(2026, 10, 23), now), WatchPeriod.today);
    expect(
      WatchPeriod.of(DateTime(2026, 10, 22, 23, 59), now),
      WatchPeriod.yesterday,
    );
    expect(WatchPeriod.of(DateTime(2026, 10, 22), now), WatchPeriod.yesterday);
    expect(
      WatchPeriod.of(DateTime(2026, 10, 21, 23, 59), now),
      WatchPeriod.recent,
    );
    expect(
      WatchPeriod.of(DateTime(2026, 11, 1), DateTime(2026, 11, 2)),
      WatchPeriod.yesterday,
    );
  });

  test(
    'seven calendar days include today and use local boundaries even with UTC timestamps',
    () {
      final now = DateTime(2026, 1, 3, 12);
      final firstDay = DateTime(2025, 12, 28);
      expect(WatchPeriod.of(firstDay.toUtc(), now.toUtc()), WatchPeriod.recent);
      expect(
        WatchPeriod.of(firstDay.subtract(const Duration(milliseconds: 1)), now),
        WatchPeriod.earlier,
      );
      expect(
        WatchPeriod.of(DateTime(2026, 1, 3).toUtc(), now),
        WatchPeriod.today,
      );
      expect(
        WatchPeriod.of(DateTime.fromMillisecondsSinceEpoch(0), now),
        WatchPeriod.earlier,
      );
    },
  );

  test(
    'groups filtered entries in chronological sections without empty sections',
    () {
      final now = DateTime(2026, 10, 23, 12);
      WatchEntry at(String id, DateTime date) => WatchEntry(
        drama: drama(id),
        episode: 1,
        position: 0,
        duration: 20,
        updatedAt: date,
      );
      final oldest = WatchEntry.fromJson({
        'drama': drama('legacy').toJson(),
        'episode': 1,
        'updatedAt': 'invalid',
      });
      final recent = at('recent', DateTime(2026, 10, 18));
      final latest = at('latest', DateTime(2026, 10, 23, 9));
      final today = at('today', DateTime(2026, 10, 23, 8));
      final grouped = groupWatchHistory([
        oldest,
        latest,
        recent,
        today,
      ], now: now);
      expect(grouped.keys, [
        WatchPeriod.today,
        WatchPeriod.recent,
        WatchPeriod.earlier,
      ]);
      expect(grouped[WatchPeriod.today], [latest, today]);
      expect(grouped[WatchPeriod.earlier], [oldest]);
      expect(groupWatchHistory([], now: now), isEmpty);
    },
  );

  test('titles match ignoring case, width and punctuation', () {
    final entry = watching(drama('a', title: '霸道总裁 · Love'));
    expect(matchesWatchTitle(entry, ''), isTrue);
    expect(matchesWatchTitle(entry, '总裁love'), isTrue);
    expect(matchesWatchTitle(entry, 'ＬＯＶＥ'), isTrue);
    expect(matchesWatchTitle(entry, '王爷'), isFalse);
  });

  test('titles match pinyin initials', () {
    final entry = watching(drama('a', title: '霸道总裁 · Love'));
    expect(matchesWatchTitle(entry, 'BDZC'), isTrue);
    expect(matchesWatchTitle(entry, 'wy'), isFalse);
  });
}
