import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'cover_image.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

const _cardSpacing = 12.0;

(int, double, double) _gridLayout(BuildContext context, double width) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => (3, 10.0, 22.0),
      FormFactor.television => (
        ((width + 20) / 120).floor().clamp(3, 8),
        20.0,
        24.0,
      ),
      FormFactor.window => (
        math.max(2, ((width + 18) / 178).floor()),
        18.0,
        24.0,
      ),
      FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 22.0),
    };

double _tileWidth(double width, int columns, double spacing) =>
    (width - (columns - 1) * spacing) / columns;

double dramaTileWidth(BuildContext context, double width) {
  final (columns, spacing, _) = _gridLayout(context, width);
  return _tileWidth(width, columns, spacing);
}

PhoneListLayout phoneLayoutForAspect(
  PhoneListLayout layout,
  double aspectRatio,
) => layout == PhoneListLayout.threeColumns && aspectRatio > 1.18
    ? PhoneListLayout.twoColumns
    : layout;

SliverGridDelegateWithFixedCrossAxisCount _posterGridDelegate(
  BuildContext context,
  double width,
  PhoneListLayout? layout, {
  double aspectRatio = 2 / 3,
}) {
  final (defaultColumns, defaultSpacing, runSpacing) = _gridLayout(
    context,
    width,
  );
  final columns =
      layout != null &&
          phoneLayoutForAspect(layout, aspectRatio) ==
              PhoneListLayout.twoColumns
      ? 2
      : defaultColumns;
  final spacing = layout != null && columns == 2
      ? phoneTwoColumnSpacing
      : defaultSpacing;
  final tile = _tileWidth(width, columns, spacing);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(
      context,
      tile,
      aspectRatio: aspectRatio,
    ),
  );
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatelessWidget {
  const DramaSliverGrid({
    super.key,
    required this.width,
    required this.phoneLayout,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.sourceTagOf,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.entered,
    this.showScore = false,
    this.exploreBlur = false,
  });
  final bool exploreBlur;
  final double width;
  final PhoneListLayout phoneLayout;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final String? Function(Drama drama)? sourceTagOf;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final Set<Object>? entered;
  final bool showScore;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: CoverAspectCache.instance.sourceChanges,
    builder: (context, _) {
      final layout = AppScope.isMobilePhone(context) ? phoneLayout : null;
      final asCard = layout == PhoneListLayout.cards;
      final sourceId = items.isEmpty ? '' : items.first.source;
      final uniformSource =
          !asCard &&
          sourceTagOf == null &&
          sourceId.isNotEmpty &&
          items.every((item) => item.source == sourceId);
      final indexById = {
        for (final (index, drama) in items.indexed) drama.id: index,
      };
      int? findItem(Key key) =>
          key is ValueKey<String> ? indexById[key.value] : null;
      final aspectRatio = uniformSource
          ? CoverAspectCache.instance.aspectForSource(sourceId)
          : 2 / 3;
      final grid = asCard
          ? null
          : _posterGridDelegate(
              context,
              width,
              layout,
              aspectRatio: aspectRatio,
            );

      Widget itemBuilder(BuildContext context, int index) {
        final drama = items[index];
        final tile = Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: grid == null
              ? null
              : (_, event) => wrapGridRow(
                  index,
                  grid.crossAxisCount,
                  items.length,
                  event,
                ),
          child: DramaTile(
            drama: drama,
            sourceTag: sourceTagOf?.call(drama),
            rank: rankOf?.call(drama),
            watched: watchedOf?.call(drama) ?? false,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            asCard: asCard,
            coverAspectRatio: aspectRatio,
            measureCoverAspect: uniformSource,
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
        final played = entered;
        if (played == null) return tile;
        return EnterOnce(
          key: ValueKey(drama.id),
          id: drama.id,
          played: played,
          index: index,
          child: tile,
        );
      }

      if (grid == null) {
        return SliverList.separated(
          itemCount: items.length,
          itemBuilder: itemBuilder,
          findItemIndexCallback: findItem,
          separatorBuilder: (_, _) => const SizedBox(height: _cardSpacing),
        );
      }
      return SliverGrid.builder(
        gridDelegate: grid,
        itemCount: items.length,
        findChildIndexCallback: findItem,
        itemBuilder: itemBuilder,
      );
    },
  );
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({super.key, required this.feed, required this.child});
  final DramaFeed? feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;
  bool _checkQueued = false;

  @override
  void initState() {
    super.initState();
    widget.feed?.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed == widget.feed) return;
    oldWidget.feed?.removeListener(_feedChanged);
    widget.feed?.addListener(_feedChanged);
    _feedChanged();
  }

  @override
  void dispose() {
    widget.feed?.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (!mounted || _checkQueued || widget.feed?.canLoadMore != true) return;
    _checkQueued = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _checkQueued = false;
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final feed = widget.feed;
      if (feed == null || !feed.canLoadMore) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions && position.extentAfter < 600) {
        feed.loadMore();
      }
    });
    binding.ensureVisualUpdate();
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    if (metrics.extentAfter < 600) _feedChanged();
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        radius: 999,
                        child: TextButton(
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                          child: Text(tr('重试')),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text(tr('已经到底了'), style: caption),
          ),
        ),
      ),
    );
  }
}

class DramaGridSkeleton extends StatefulWidget {
  const DramaGridSkeleton({
    super.key,
    required this.padding,
    required this.phoneLayout,
    this.sourceId,
  });
  final EdgeInsets padding;
  final PhoneListLayout phoneLayout;
  final String? sourceId;

  @override
  State<DramaGridSkeleton> createState() => _DramaGridSkeletonState();
}

class _DramaGridSkeletonState extends State<DramaGridSkeleton>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final _opacity = Tween(
    begin: .45,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Motion.standard));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('正在加载'),
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding;
          final width = constraints.maxWidth - padding.horizontal;
          final layout = AppScope.isMobilePhone(context)
              ? widget.phoneLayout
              : null;
          final sourceId = widget.sourceId;
          final aspectRatio = sourceId != null
              ? CoverAspectCache.instance.aspectForSource(sourceId)
              : 2 / 3;
          final grid = layout == PhoneListLayout.cards
              ? null
              : _posterGridDelegate(
                  context,
                  width,
                  layout,
                  aspectRatio: aspectRatio,
                );
          final extent =
              grid?.mainAxisExtent ??
              DramaCardLayout.minimumExtentFor(
                aspectRatio,
                width,
                MediaQuery.textScalerOf(context),
              );
          final runSpacing = grid?.mainAxisSpacing ?? _cardSpacing;
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (extent + runSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          final fill = Theme.of(context).colorScheme.surfaceContainerHighest;
          return FadeTransition(
            opacity: _opacity,
            child: grid == null
                ? ListView.separated(
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: padding,
                    itemCount: rows,
                    itemBuilder: (context, _) => _SkeletonTile(
                      fill: fill,
                      asCard: true,
                      aspectRatio: aspectRatio,
                    ),
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: _cardSpacing),
                  )
                : GridView.builder(
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: padding,
                    gridDelegate: grid,
                    itemCount: rows * grid.crossAxisCount,
                    itemBuilder: (context, _) =>
                        _SkeletonTile(fill: fill, aspectRatio: aspectRatio),
                  ),
          );
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({
    required this.fill,
    this.asCard = false,
    this.aspectRatio = 2 / 3,
  });
  final Color fill;
  final bool asCard;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.3;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) * 1.3;
    Widget bar(double height, double width) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height: height,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: width,
          heightFactor: .7,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    );
    final cover = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(12),
      ),
    );
    if (asCard) {
      final portrait = aspectRatio < .85;
      final title =
          scaler.scale(DramaCardLayout.titleSize) * DramaCardLayout.titleHeight;
      final body =
          scaler.scale(DramaCardLayout.bodySize) * DramaCardLayout.bodyHeight;
      return Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: DramaCardLayout.borderRadius,
        clipBehavior: Clip.antiAlias,
        child: DramaCardLayout(
          coverAspectRatio: aspectRatio,
          cover: portrait ? cover : ColoredBox(color: fill),
          info: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: DramaCardLayout.infoSpacing,
            children: [
              Column(children: [bar(title, .9), bar(title, .6)]),
              bar(body, .55),
              Column(
                children: [
                  bar(body, .9),
                  if (portrait) ...[bar(body, .9), bar(body, .75)],
                ],
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(aspectRatio: aspectRatio, child: cover),
        const SizedBox(height: 9),
        bar(title, .9),
        bar(title, .6),
        const SizedBox(height: 4),
        bar(subtitle, .4),
      ],
    );
  }
}
