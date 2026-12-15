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
  _SearchRun? _completed;

  Future<void> start(
    String query,
    Iterable<SourceSite> sources, {
    required void Function(AggregateSearchProgress) onProgress,
  }) {
    cancel();
    final unique = {for (final site in sources) site.id: site};
    final ordered = unique.values.toList();
    return _begin(_SearchRun(_generation, query, ordered, ordered, onProgress));
  }

  Future<void> retryFailed() async {
    final completed = _completed;
    if (completed == null || completed.failed.isEmpty) return;
    cancel();
    final pending = [
      for (final site in completed.sources)
        if (completed.failed.contains(site.id)) site,
    ];
    final run = _SearchRun(
      _generation,
      completed.query,
      completed.sources,
      pending,
      completed.onProgress,
    )..matches.addAll(completed.matches);
    await _begin(run);
  }

  Future<void> _begin(_SearchRun run) {
    _active = run;
    _publish(run);
    _pump();
    return run.done.future;
  }

  void cancel() {
    _generation++;
    final active = _active;
    _active = null;
    _completed = null;
    active?.done.complete();
  }

  void _pump() {
    final run = _active;
    if (run == null) return;
    while (identical(_active, run) &&
        _inFlight < maxConcurrent &&
        run.next < run.pending.length) {
      final source = run.pending[run.next++];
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
        if (page == null || page.warning.isNotEmpty) run.failed.add(source.id);
        if (page != null) {
          final items = _matchesFor(source.id, [
            if (page.warning.isNotEmpty) ...?run.matches[source.id],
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
    final progress = AggregateSearchProgress._(
      totalSources: run.sources.length,
      searchedSources: run.searched,
      failedSources: run.failed.length,
      matches: Map.unmodifiable({
        for (final source in run.sources) source.id: ?run.matches[source.id],
      }),
    );
    if (progress.complete) {
      _active = null;
      if (run.failed.isNotEmpty) _completed = run;
      run.done.complete();
    }
    run.onProgress(progress);
  }
}

class _SearchRun {
  _SearchRun(
    this.generation,
    this.query,
    this.sources,
    this.pending,
    this.onProgress,
  ) : searched = sources.length - pending.length;

  final int generation;
  final String query;
  final List<SourceSite> sources;
  final List<SourceSite> pending;
  final void Function(AggregateSearchProgress) onProgress;
  final done = Completer<void>();
  final matches = <String, List<Drama>>{};
  int next = 0;
  int searched;
  final failed = <String>{};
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
