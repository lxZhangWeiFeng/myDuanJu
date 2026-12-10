import 'dart:async';

import 'models.dart';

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

class AggregateSearchProgress {
  const AggregateSearchProgress._({
    required this.totalSources,
    required this.searchedSources,
    required this.failedSources,
    required this.matches,
  });

  final int totalSources;
  final int searchedSources;
  final int failedSources;
  final Map<String, List<Drama>> matches;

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
    this.maxConcurrent = 4,
    this.sourceTimeout = const Duration(seconds: 12),
  }) : assert(maxConcurrent > 0);

  final AggregateSearchLoader load;
  final int maxConcurrent;
  final Duration sourceTimeout;

  int _generation = 0;
  int _inFlight = 0;
  _SearchRun? _active;

  Future<void> start(
    String query,
    Iterable<SourceSite> sources, {
    required void Function(AggregateSearchProgress) onProgress,
  }) {
    cancel();
    final unique = {for (final site in sources) site.id: site};
    final run = _SearchRun(
      _generation,
      query,
      unique.values.toList(),
      onProgress,
    );
    _active = run;
    _publish(run);
    _pump();
    return run.done.future;
  }

  void cancel() {
    _generation++;
    final active = _active;
    _active = null;
    active?.done.complete();
  }

  void _pump() {
    final run = _active;
    if (run == null) return;
    while (identical(_active, run) &&
        _inFlight < maxConcurrent &&
        run.next < run.sources.length) {
      final source = run.sources[run.next++];
      _inFlight++;
      unawaited(_fetch(run, source));
    }
  }

  Future<void> _fetch(_SearchRun run, SourceSite source) async {
    CatalogPage? page;
    try {
      page = await Future<CatalogPage>.sync(
        () => load(source, run.query, sourceTimeout),
      ).timeout(sourceTimeout);
    } catch (_) {}
    _inFlight--;
    try {
      if (run.generation == _generation) {
        run.searched++;
        if (page == null || page.warning.isNotEmpty) run.failed++;
        if (page != null) {
          final items = _matchesFor(source.id, page.items);
          if (items.isNotEmpty) run.matches[source.id] = items;
        }
        _publish(run);
      }
    } finally {
      _pump();
    }
  }

  void _publish(_SearchRun run) {
    final progress = AggregateSearchProgress._(
      totalSources: run.sources.length,
      searchedSources: run.searched,
      failedSources: run.failed,
      matches: Map.unmodifiable({
        for (final source in run.sources) source.id: ?run.matches[source.id],
      }),
    );
    if (progress.complete) {
      _active = null;
      run.done.complete();
    }
    run.onProgress(progress);
  }
}

class _SearchRun {
  _SearchRun(this.generation, this.query, this.sources, this.onProgress);

  final int generation;
  final String query;
  final List<SourceSite> sources;
  final void Function(AggregateSearchProgress) onProgress;
  final done = Completer<void>();
  final matches = <String, List<Drama>>{};
  int next = 0;
  int searched = 0;
  int failed = 0;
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
