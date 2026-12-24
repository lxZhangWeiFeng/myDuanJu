import 'aggregate_search.dart';
import 'models.dart';
import 'source_health.dart';

const automaticCrossSourceLimit = 8;

List<SourceSite> crossSourceTargets(
  Iterable<SourceSite> allowed, {
  required String origin,
  required Set<String> pinned,
  required SourceHealthRegistry health,
}) {
  final eligible = aggregateSearchSources(
    allowed,
    currentId: origin,
  ).where((site) => site.id != origin).indexed.toList();
  eligible.sort((a, b) {
    final left = a.$2.id;
    final right = b.$2.id;
    final priority = (pinned.contains(right) ? 1 : 0).compareTo(
      pinned.contains(left) ? 1 : 0,
    );
    if (priority != 0) return priority;
    final quality = health.compare(left, right);
    return quality != 0 ? quality : a.$1.compareTo(b.$1);
  });
  return [for (final entry in eligible) entry.$2];
}

List<Drama> crossSourceMatches(String title, Iterable<Drama> results) {
  final key = normalizeDramaTitle(title);
  if (key.isEmpty) return const [];
  final matching = results.where(
    (drama) => normalizeDramaTitle(drama.title) == key,
  );
  return groupAggregateDramas(matching).firstOrNull?.candidates ?? const [];
}
