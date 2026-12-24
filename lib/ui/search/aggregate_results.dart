import 'dart:async';

import 'package:flutter/material.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../models.dart';
import '../theme/android_design.dart';
import '../widgets/source_health_badge.dart';

class AggregatePresentationToggle extends StatelessWidget {
  const AggregatePresentationToggle({
    super.key,
    required this.grouped,
    required this.onChanged,
  });

  final bool grouped;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: CineSpace.spaceXS,
    children: [
      ChoiceChip(
        label: Text(tr('聚合')),
        selected: grouped,
        onSelected: (_) => onChanged(true),
      ),
      ChoiceChip(
        label: Text(tr('分源')),
        selected: !grouped,
        onSelected: (_) => onChanged(false),
      ),
    ],
  );
}

class AggregatePaging extends StatelessWidget {
  const AggregatePaging({
    super.key,
    required this.progress,
    required this.loadMore,
    required this.child,
  });

  final AggregateSearchProgress? progress;
  final Future<void> Function() loadMore;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          final current = progress;
          if (current != null &&
              current.complete &&
              current.hasMore &&
              !current.loadingMore &&
              notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical &&
              (notification.scrollDelta ?? 0) > 0 &&
              notification.metrics.extentAfter < 320) {
            unawaited(loadMore());
          }
          return false;
        },
        child: child,
      );
}

class AggregateMoreButton extends StatelessWidget {
  const AggregateMoreButton({
    super.key,
    required this.progress,
    required this.loadMore,
    required this.retry,
  });

  final AggregateSearchProgress progress;
  final Future<void> Function() loadMore;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: Wrap(
      alignment: WrapAlignment.center,
      spacing: CineSpace.spaceXS,
      children: [
        if (progress.loadingMore)
          const CircularProgressIndicator()
        else if (progress.hasMore)
          TextButton(onPressed: loadMore, child: Text(tr('加载更多'))),
        if (progress.complete &&
            progress.failedSources > 0 &&
            !progress.loadingMore)
          TextButton(onPressed: retry, child: Text(tr('重试'))),
      ],
    ),
  );
}

class AggregateGroupSliver extends StatelessWidget {
  const AggregateGroupSliver({
    super.key,
    required this.groups,
    required this.onOpen,
  });

  final List<AggregateDramaGroup> groups;
  final ValueChanged<Drama> onOpen;

  Future<void> _compare(BuildContext context, AggregateDramaGroup group) async {
    final result = await showModalBottomSheet<Drama>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(
                group.bestDrama.title,
                style: AppDesign.of(context).pageTitle,
              ),
            ),
            for (final drama in group.candidates)
              ListTile(
                title: Text(SourceSite.byId(drama.source).name),
                subtitle: Text(
                  '${tr('共 {0} 集', [drama.episodes])} · ${drama.releaseLabel}',
                ),
                trailing: SourceHealthBadge(id: drama.source, compact: true),
                onTap: () => Navigator.pop(context, drama),
              ),
          ],
        ),
      ),
    );
    if (context.mounted && result != null) onOpen(result);
  }

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: groups.length,
    itemBuilder: (context, index) {
      final group = groups[index];
      final best = group.bestDrama;
      return Card(
        child: ListTile(
          title: Text(best.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${tr('{0} 源 · 最高 {1} 集', [group.sourceCount, group.maxEpisodes])} · ${SourceSite.byId(best.source).name}',
            style: tabular(AppDesign.of(context).meta),
          ),
          trailing: group.sourceCount > 1
              ? IconButton(
                  tooltip: tr('比较站源'),
                  onPressed: () => _compare(context, group),
                  icon: const Icon(Icons.compare_arrows_rounded),
                )
              : null,
          onTap: () => onOpen(best),
        ),
      );
    },
  );
}
