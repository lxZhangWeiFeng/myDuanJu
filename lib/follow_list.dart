import 'dart:math' as math;

import 'catalog_sort.dart';
import 'follow_state.dart';
import 'models.dart';

enum FollowStatus {
  all,
  updated,
  unfinished,
  finished;

  bool matches(FollowEntry entry) => switch (this) {
    all => true,
    updated => entry.hasUpdates,
    unfinished => !entry.finished,
    finished => entry.finished,
  };
}

class FollowEntry {
  const FollowEntry({
    required this.key,
    required this.displayDrama,
    required this.followedDramas,
    required this.seasonCount,
    required this.watchingSeason,
    required this.hasUpdates,
    required this.finished,
    required this.updateBadge,
    required this.searchableTitles,
  });

  final String key;
  final Drama displayDrama;
  final List<Drama> followedDramas;
  final int seasonCount;
  final int? watchingSeason;
  final bool hasUpdates;
  final bool finished;
  final String? updateBadge;
  final List<String> searchableTitles;

  String get source => followedDramas.first.source;
  bool get isSeries => seasonCount >= 2;
  Set<String> get followedIds => {for (final drama in followedDramas) drama.id};
}

List<SourceSite> followedSources(List<Drama> dramas) => [
  for (final site in SourceSite.values)
    if (dramas.any((drama) => drama.source == site.id)) site,
];

bool matchesFollowTitle(Drama drama, String query) =>
    matchesTitle(drama.title, query);

bool matchesFollowEntry(FollowEntry entry, String query) =>
    query.trim().isEmpty ||
    entry.searchableTitles.any((title) => matchesTitle(title, query));

Iterable<FollowEntry> matchingFollows(
  Iterable<FollowEntry> entries, {
  String source = '',
  String query = '',
}) => entries.where(
  (entry) =>
      (source.isEmpty || entry.source == source) &&
      matchesFollowEntry(entry, query),
);

bool _finishedWatching(Drama drama, WatchEntry? watch, int knownEpisodes) {
  if (watch == null || !watch.finished) return false;
  final latest = math.max(
    knownEpisodes,
    math.max(drama.episodes, watch.drama.episodes),
  );
  return latest > 0 && watch.episode >= latest;
}

String? _sourceOf(String id) {
  final colon = id.indexOf(':');
  return colon > 0 ? id.substring(0, colon) : null;
}

List<FollowEntry> groupFollowedDramas(
  List<Drama> follows, {
  required FollowState? Function(String id) stateOf,
  required WatchEntry? Function(String id) watchOf,
}) {
  if (follows.isEmpty) return const [];

  final parent = <String, String>{
    for (final drama in follows) drama.id: drama.id,
  };
  String find(String id) {
    final p = parent[id] ?? id;
    if (p == id) return id;
    final root = find(p);
    parent[id] = root;
    return root;
  }

  void union(String a, String b) {
    final ra = find(a);
    final rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  final validCatalogs = <String, List<SeriesSeasonEntry>>{};
  for (final drama in follows) {
    final raw = stateOf(drama.id)?.seriesCatalog ?? const [];
    if (raw.length < 2) continue;
    final sameSource = [
      for (final item in raw)
        if (_sourceOf(item.id) == drama.source) item,
    ];
    if (sameSource.length < 2 ||
        !sameSource.any((item) => item.id == drama.id)) {
      continue;
    }
    validCatalogs[drama.id] = sameSource;
    for (final item in sameSource) {
      parent.putIfAbsent(item.id, () => item.id);
      union(drama.id, item.id);
    }
  }

  final grouped = <String, List<Drama>>{};
  for (final drama in follows) {
    grouped.putIfAbsent(find(drama.id), () => <Drama>[]).add(drama);
  }

  final entries = <FollowEntry>[];
  for (final groupDramas in grouped.values) {
    final mergedCatalog = normalizeSeriesCatalog([
      for (final drama in groupDramas) ...?validCatalogs[drama.id],
    ]);

    if (mergedCatalog.length < 2) {
      final drama = groupDramas.first;
      final state = stateOf(drama.id);
      entries.add(
        FollowEntry(
          key: drama.id,
          displayDrama: drama,
          followedDramas: List.unmodifiable(groupDramas),
          seasonCount: 0,
          watchingSeason: null,
          hasUpdates: state?.hasUpdates ?? false,
          finished: _finishedWatching(
            drama,
            watchOf(drama.id),
            state?.knownEpisodes ?? 0,
          ),
          updateBadge: state?.updateBadge,
          searchableTitles: [if (drama.title.trim().isNotEmpty) drama.title],
        ),
      );
      continue;
    }

    final followedById = {for (final drama in groupDramas) drama.id: drama};
    final followedIds = followedById.keys.toSet();

    SeriesSeasonEntry? latestEntry;
    WatchEntry? latestWatch;
    for (final item in mergedCatalog) {
      final watch = watchOf(item.id);
      if (watch == null) continue;
      if (latestWatch == null ||
          watch.updatedAt.isAfter(latestWatch.updatedAt) ||
          (watch.updatedAt.isAtSameMomentAs(latestWatch.updatedAt) &&
              item.season > latestEntry!.season)) {
        latestEntry = item;
        latestWatch = watch;
      }
    }

    final int? watchingSeason;
    final Drama displayDrama;
    if (latestEntry != null && latestWatch != null) {
      watchingSeason = latestEntry.season;
      final followed = followedById[latestEntry.id];
      displayDrama = followed != null
          ? latestWatch.drama.merge(followed)
          : latestWatch.drama;
    } else {
      watchingSeason = null;
      final seasonById = {
        for (final item in mergedCatalog) item.id: item.season,
      };
      var primary = groupDramas.first;
      var bestSeason = seasonById[primary.id] ?? 1 << 20;
      for (final candidate in groupDramas.skip(1)) {
        final number = seasonById[candidate.id] ?? 1 << 20;
        if (number < bestSeason) {
          primary = candidate;
          bestSeason = number;
        }
      }
      displayDrama = primary;
    }

    var totalNewEpisodes = 0;
    final unreadById = <String, SeriesSeasonNotice>{};
    for (final drama in groupDramas) {
      final state = stateOf(drama.id);
      if (state == null) continue;
      totalNewEpisodes += state.newEpisodes;
      for (final notice in state.unreadSeasons) {
        if (followedIds.contains(notice.id) || watchOf(notice.id) != null) {
          continue;
        }
        final previous = unreadById[notice.id];
        if (previous == null || notice.season > previous.season) {
          unreadById[notice.id] = notice;
        }
      }
    }
    final unreadSeasons = unreadById.values.toList()
      ..sort((a, b) => a.season.compareTo(b.season));
    final hasUpdates = totalNewEpisodes > 0 || unreadSeasons.isNotEmpty;
    final updateBadge = formatUpdateBadge(
      newEpisodes: totalNewEpisodes,
      unreadSeasons: unreadSeasons,
    );

    final titles = <String>{
      if (displayDrama.title.trim().isNotEmpty) displayDrama.title,
      for (final drama in groupDramas)
        if (drama.title.trim().isNotEmpty) drama.title,
      for (final item in mergedCatalog)
        if (item.title.trim().isNotEmpty) item.title,
    };

    entries.add(
      FollowEntry(
        key: 'series:${mergedCatalog.first.id}',
        displayDrama: displayDrama,
        followedDramas: List.unmodifiable(groupDramas),
        seasonCount: mergedCatalog.length,
        watchingSeason: watchingSeason,
        hasUpdates: hasUpdates,
        finished: _finishedWatching(
          displayDrama,
          latestWatch,
          stateOf(displayDrama.id)?.knownEpisodes ?? 0,
        ),
        updateBadge: updateBadge,
        searchableTitles: List.unmodifiable(titles),
      ),
    );
  }

  return entries;
}
