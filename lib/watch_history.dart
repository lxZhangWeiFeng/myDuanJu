import 'app_language.dart';
import 'catalog_sort.dart';
import 'models.dart';

enum WatchPeriod {
  today,
  yesterday,
  recent,
  earlier;

  String get label => switch (this) {
    today => tr('今天'),
    yesterday => tr('昨天'),
    recent => tr('近 7 天'),
    earlier => tr('更早'),
  };

  static WatchPeriod of(DateTime watched, DateTime now) {
    final local = now.toLocal();
    DateTime midnight(int daysAgo) =>
        DateTime(local.year, local.month, local.day - daysAgo);
    if (watched.millisecondsSinceEpoch <= 0) return earlier;
    if (!watched.isBefore(midnight(0))) return today;
    if (!watched.isBefore(midnight(1))) return yesterday;
    if (!watched.isBefore(midnight(6))) return recent;
    return earlier;
  }
}

Map<WatchPeriod, List<WatchEntry>> groupWatchHistory(
  Iterable<WatchEntry> entries, {
  required DateTime now,
}) {
  final periods = <WatchPeriod, List<WatchEntry>>{};
  for (final entry in entries) {
    (periods[WatchPeriod.of(entry.updatedAt, now)] ??= []).add(entry);
  }
  return {for (final period in WatchPeriod.values) period: ?periods[period]};
}

List<SourceSite> watchedSources(List<WatchEntry> history) => [
  for (final site in SourceSite.values)
    if (history.any((entry) => entry.drama.source == site.id)) site,
];

bool matchesWatchTitle(WatchEntry entry, String query) =>
    matchesTitle(entry.drama.title, query);
