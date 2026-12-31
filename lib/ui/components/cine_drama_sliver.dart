import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import 'cine_cards.dart';
import 'cine_poster_card.dart';

class CineDramaSliver extends StatelessWidget {
  const CineDramaSliver({
    super.key,
    required this.store,
    required this.items,
    required this.onOpen,
    required this.onMore,
    this.rankOf,
    this.sourceId,
    this.labelSources = false,
    this.loading = false,
    this.gridOnly = false,
    this.animateSkeleton = true,
  });

  final LocalStore store;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama> onMore;
  final int? Function(Drama)? rankOf;
  final String? sourceId;
  final bool labelSources;
  final bool loading;
  final bool gridOnly;
  final bool animateSkeleton;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: CoverAspectCache.instance.sourceChanges,
    builder: (context, _) => SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        final animate =
            animateSkeleton &&
            ShellForeground.of(context) &&
            ModalRoute.isCurrentOf(context) != false;
        final aspect = sourceId == null
            ? 2 / 3
            : CoverAspectCache.instance.aspectForSource(sourceId!);
        final orientation = CoverAspectCache.classify(aspect);
        final wideArt = orientation == CoverOrientation.landscape;
        final posterRatio = orientation == CoverOrientation.portrait
            ? CinePosterTile.aspectRatio
            : aspect;
        final phone = isCompactUi(context);
        final desktop = isDesktopUi(context) && !phone;
        final layout = phoneLayoutForAspect(store.phoneListLayout, aspect);
        if (phone && layout == PhoneListLayout.cards && !gridOnly) {
          return SliverList.separated(
            itemCount: loading ? 3 : items.length,
            separatorBuilder: (_, _) =>
                const SizedBox(height: CineSpace.spaceSM),
            itemBuilder: (context, index) => loading
                ? _MagazineSkeleton(
                    announceLoading: index == 0,
                    animate: animate,
                  )
                : _magazine(context, items[index]),
          );
        }
        final baseWidth = wideArt
            ? (desktop ? 224 : 180)
            : (desktop ? 164 : 138);
        final columns = phone
            ? (layout == PhoneListLayout.threeColumns ? 3 : 2)
            : (width / baseWidth).floor().clamp(2, 8);
        final gap = desktop
            ? CineSpace.spaceMD
            : columns == 3
            ? 10.0
            : CineSpace.spaceSM;
        final tileWidth = (width - gap * (columns - 1)) / columns;
        return SliverGrid.builder(
          itemCount: loading ? columns * 3 : items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
            mainAxisExtent: CinePosterTile.extentFor(
              context,
              tileWidth,
              coverAspectRatio: posterRatio,
            ),
          ),
          itemBuilder: (context, index) {
            if (loading) {
              return CinePosterSkeleton(
                coverAspectRatio: posterRatio,
                announceLoading: index == 0,
                animate: animate,
              );
            }
            final drama = items[index];
            final stats = [
              if (drama.category.isNotEmpty) drama.category,
              if (drama.score.isNotEmpty) '★ ${drama.score}',
            ];
            return CoverAspectBuilder(
              key: ValueKey(drama.id),
              drama: drama,
              builder: (context, ratio) => CinePosterTile(
                drama: drama,
                rank: rankOf?.call(drama),
                subtitle: stats.join(' · '),
                sourceLabel: labelSources
                    ? SourceSite.byId(drama.source).name
                    : null,
                watched: store.watched(drama.id) != null,
                coverAspectRatio: posterRatio,
                smartFill: CoverAspectCache.classify(ratio) != orientation,
                onTap: () => onOpen(drama),
                onLongPress: () => onMore(drama),
              ),
            );
          },
        );
      },
    ),
  );

  Widget _magazine(BuildContext context, Drama drama) => ListenableBuilder(
    listenable: store.followListenable,
    builder: (context, _) => CineMagazineCard(
      key: ValueKey(drama.id),
      drama: drama,
      rank: rankOf?.call(drama),
      sourceLabel: labelSources ? SourceSite.byId(drama.source).name : null,
      watched: store.watched(drama.id) != null,
      following: store.isFavorite(drama.id),
      onTap: () => onOpen(drama),
      onLongPress: () => onMore(drama),
      onToggleFollow: () => quickFollow(context, store, drama),
    ),
  );
}

class CineFeedFooter extends StatelessWidget {
  const CineFeedFooter({super.key, required this.feed});

  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    if (feed.error.isEmpty && !feed.loadingMore && feed.hasMore) {
      return const SizedBox(height: 8);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: feed.loadingMore
            ? const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            : feed.error.isNotEmpty
            ? Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.center,
                children: [
                  if (feed.warning.isEmpty)
                    Text(
                      feed.error,
                      style: design.meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  CineFilterPill(
                    label: tr('重试'),
                    icon: Icons.refresh_rounded,
                    onPressed: feed.hasMore
                        ? feed.loadMore
                        : () => feed.reload(force: true),
                  ),
                ],
              )
            : Text(tr('已经到底了'), style: design.meta),
      ),
    );
  }
}

class _MagazineSkeleton extends StatelessWidget {
  const _MagazineSkeleton({
    required this.announceLoading,
    required this.animate,
  });

  final bool announceLoading;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final fill = AppDesign.of(context).shimmerBase;
    return CineGroupedCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          Flexible(
            flex: 2,
            child: CinePosterSkeleton(
              announceLoading: announceLoading,
              animate: animate,
            ),
          ),
          Expanded(
            flex: 3,
            child: CineShimmer(
              animate: animate,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  for (final (width, height) in [
                    (1.0, 14.0),
                    (.76, 11.0),
                    (1.0, 9.0),
                    (.88, 9.0),
                  ])
                    FractionallySizedBox(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: width,
                      child: Container(
                        height: height,
                        decoration: BoxDecoration(
                          color: fill,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
