import 'dart:async';

import 'models.dart';

final _titleDecorations = RegExp(r'[\s\p{P}\p{Z}|<>]+$', unicode: true);
final _titleSeparators = RegExp(r'[\s\p{P}\p{Z}|<>]+', unicode: true);
final _titleEdition = RegExp(
  r'(?:国语版?|普通话版?|粤语版?|完整版|未删减版|高清版?|超清版?|全集|(?<![a-z0-9])(?:fhd|uhd|hd|[248]k|(?:720|1080|1440|2160)p))$',
  caseSensitive: false,
);

String dramaSearchTitle(String title) {
  var value = String.fromCharCodes(
    title.runes.map(
      (rune) => switch (rune) {
        0x3000 => 0x20,
        >= 0xff01 && <= 0xff5e => rune - 0xfee0,
        _ => rune,
      },
    ),
  ).trim();
  while (value.isNotEmpty) {
    final stripped = value.replaceFirst(_titleDecorations, '');
    final match = _titleEdition.firstMatch(stripped);
    if (match == null || match.start == 0) return stripped;
    value = stripped
        .substring(0, match.start)
        .replaceFirst(_titleDecorations, '');
  }
  return value;
}

String normalizeDramaTitle(String title) =>
    dramaSearchTitle(title).toLowerCase().replaceAll(_titleSeparators, '');

class AggregateDramaGroup {
  AggregateDramaGroup._(this.candidates);

  final List<Drama> candidates;
  Drama get bestDrama => candidates.first;
  int get sourceCount => candidates.length;
  int get maxEpisodes => bestDrama.episodes;
}

List<AggregateDramaGroup> groupAggregateDramas(
  Iterable<Drama> items, {
  Set<String> pinned = const {},
  int Function(String, String)? compareHealth,
}) {
  final groups = <String, List<Drama>>{};
  final order = <String, int>{};
  for (final item in items) {
    final key = normalizeDramaTitle(item.title);
    order.putIfAbsent(item.source, () => order.length);
    (groups[key.isEmpty ? '\u0000${item.id}' : key] ??= []).add(item);
  }
  bool finished(Drama item) =>
      item.releaseStatus == 'finished' || item.releaseStatus == 'completed';
  int compare(Drama a, Drama b) {
    var result = b.episodes.compareTo(a.episodes);
    if (result != 0) return result;
    result = (finished(b) ? 1 : 0).compareTo(finished(a) ? 1 : 0);
    if (result != 0) return result;
    result = compareHealth?.call(a.source, b.source) ?? 0;
    if (result != 0) return result;
    result = (pinned.contains(b.source) ? 1 : 0).compareTo(
      pinned.contains(a.source) ? 1 : 0,
    );
    if (result != 0) return result;
    result = order[a.source]!.compareTo(order[b.source]!);
    return result != 0 ? result : a.id.compareTo(b.id);
  }

  return groups.values
      .map((candidates) {
        candidates.sort(compare);
        final bestBySource = <String, Drama>{};
        for (final drama in candidates) {
          bestBySource.putIfAbsent(drama.source, () => drama);
        }
        return AggregateDramaGroup._(List.unmodifiable(bestBySource.values));
      })
      .toList(growable: false);
}

List<SourceSite> aggregateSearchSources(
  Iterable<SourceSite> allowed, {
  required String currentId,
  Set<String>? onlyPinned,
}) {
  final available = {
    for (final site in allowed)
      if (site.available) site.id: site,
  };
  final current = available[currentId];
  final eligible = available.values.where(
    (site) =>
        (!site.adult || current?.adult == true) &&
        (onlyPinned == null || onlyPinned.contains(site.id)),
  );
  return [
    ...eligible.where((site) => site.id == currentId),
    ...eligible.where((site) => site.id != currentId),
  ];
}

typedef AggregateSearchLoader =
    Future<CatalogPage> Function(SourceSite, String, Duration);
typedef AggregateSearchPageLoader =
    Future<CatalogPage> Function(SourceSite, String, int, Duration);

class AggregateSearchProgress {
  const AggregateSearchProgress._({
    required this.totalSources,
    required this.searchedSources,
    required this.failedSources,
    required this.matches,
    required this.hasMore,
    required this.loadingMore,
  });

  final int totalSources;
  final int searchedSources;
  final int failedSources;
  final Map<String, List<Drama>> matches;
  final bool hasMore;
  final bool loadingMore;

  bool get complete => searchedSources == totalSources;
  int get totalResults =>
      matches.values.fold(0, (count, items) => count + items.length);

  List<Drama> resultsFor(String sourceId) => sourceId.isEmpty
      ? [for (final items in matches.values) ...items]
      : matches[sourceId] ?? const [];
}

class AggregateSearch {
  AggregateSearch({
    required this.load,
    this.loadPage,
    this.maxConcurrent = 4,
    this.sourceTimeout = const Duration(seconds: 12),
  }) : assert(maxConcurrent > 0);

  final AggregateSearchLoader load;
  final AggregateSearchPageLoader? loadPage;
  final int maxConcurrent;
  final Duration sourceTimeout;

  _SearchRun? _active;
  _SearchRun? _completed;

  Future<void> start(
    String query,
    Iterable<SourceSite> sources, {
    required void Function(AggregateSearchProgress) onProgress,
  }) {
    cancel();
    final ordered = {for (final site in sources) site.id: site}.values.toList();
    return _begin(
      _SearchRun(query, ordered, onProgress)
        ..pending = {for (final site in ordered) site: 1}.entries.toList(),
    );
  }

  Future<void> retryFailed() => _continue(retry: true);
  Future<void> loadMore() => _continue(retry: false);

  Future<void> _continue({required bool retry}) async {
    final previous = _completed;
    if (_active != null || previous == null) return;
    final pending = [
      for (final site in previous.sources)
        if ((retry ? previous.failed : previous.nextPages)[site.id]
            case final page?)
          MapEntry(site, page),
    ];
    if (pending.isEmpty) return;
    final paging = !retry || pending.every((entry) => entry.value > 1);
    final run =
        _SearchRun(previous.query, previous.sources, previous.onProgress)
          ..paging = paging
          ..searched = paging
              ? previous.sources.length
              : previous.sources.length -
                    pending.where((entry) => entry.value == 1).length
          ..pending = pending
          ..matches.addAll(previous.matches)
          ..failed.addAll(previous.failed)
          ..nextPages.addAll(previous.nextPages);
    for (final entry in pending) {
      run.failed.remove(entry.key.id);
      run.nextPages.remove(entry.key.id);
    }
    await _begin(run);
  }

  Future<void> _begin(_SearchRun run) {
    _active = run;
    _publish(run);
    _pump();
    return run.done.future;
  }

  void cancel() {
    final active = _active;
    _active = null;
    _completed = null;
    active?.done.complete();
  }

  void _pump() {
    final run = _active;
    if (run == null) return;
    while (identical(_active, run) &&
        run.inFlight < maxConcurrent &&
        run.next < run.pending.length) {
      final entry = run.pending[run.next++];
      run.inFlight++;
      unawaited(_fetch(run, entry.key, entry.value));
    }
  }

  Future<void> _fetch(_SearchRun run, SourceSite source, int number) async {
    CatalogPage? page;
    try {
      page = await Future<CatalogPage>.sync(
        () => number == 1
            ? load(source, run.query, sourceTimeout)
            : loadPage!(source, run.query, number, sourceTimeout),
      ).timeout(sourceTimeout);
    } catch (_) {}
    run.inFlight--;
    try {
      if (identical(_active, run)) {
        run.processed++;
        if (!run.paging && number == 1) run.searched++;
        if (page == null || page.warning.isNotEmpty) {
          run.failed[source.id] = number;
        } else if (page.hasMore && loadPage != null) {
          run.nextPages[source.id] = number + 1;
        }
        if (page != null) {
          final items = _matchesFor(source.id, [
            if (number > 1 || page.warning.isNotEmpty)
              ...?run.matches[source.id],
            ...page.items,
          ]);
          if (items.isEmpty) {
            run.matches.remove(source.id);
          } else {
            run.matches[source.id] = items;
          }
        }
        _publish(run);
      }
    } finally {
      _pump();
    }
  }

  void _publish(_SearchRun run) {
    final done = run.processed == run.pending.length;
    final progress = AggregateSearchProgress._(
      totalSources: run.sources.length,
      searchedSources: run.searched,
      failedSources: run.failed.length,
      hasMore: run.nextPages.isNotEmpty,
      loadingMore: run.pending.any((entry) => entry.value > 1) && !done,
      matches: Map.unmodifiable({
        for (final source in run.sources) source.id: ?run.matches[source.id],
      }),
    );
    if (done) {
      _active = null;
      _completed = run;
      run.done.complete();
    }
    run.onProgress(progress);
  }
}

class _SearchRun {
  _SearchRun(this.query, this.sources, this.onProgress);

  final String query;
  final List<SourceSite> sources;
  final void Function(AggregateSearchProgress) onProgress;
  final done = Completer<void>();
  final matches = <String, List<Drama>>{};
  final failed = <String, int>{};
  final nextPages = <String, int>{};
  late List<MapEntry<SourceSite, int>> pending;
  int next = 0;
  int inFlight = 0;
  int searched = 0;
  int processed = 0;
  bool paging = false;
}

List<Drama> _matchesFor(String source, Iterable<Drama> items) {
  final byId = <String, Drama>{};
  final prefix = '$source:';
  for (final item in items) {
    if (item.source != source ||
        !item.id.startsWith(prefix) ||
        item.id.length <= prefix.length) {
      continue;
    }
    byId.update(
      item.id,
      (previous) => previous.merge(item),
      ifAbsent: () => item,
    );
  }
  return List.unmodifiable(byId.values);
}
