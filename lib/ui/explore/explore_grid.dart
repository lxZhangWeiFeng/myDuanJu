import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../theme/app_design.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/drama_grid.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_drama_sliver.dart';
import '../shell/shell_metrics.dart';
import 'explore_hero.dart';
import '../components/cine_poster_card.dart';

class ExploreGrid extends StatelessWidget {
  const ExploreGrid({
    super.key,
    required this.scrollKey,
    required this.store,
    required this.feed,
    required this.items,
    required this.watchedChanges,
    required this.source,
    required this.top,
    required this.controller,
    required this.refreshKey,
    required this.onRefresh,
    required this.onOpen,
    required this.onDetail,
    required this.onPlay,
    required this.onMore,
    required this.onScroll,
    required this.selected,
    this.slow = false,
    this.layout = '',
    this.header,
    this.rankOf,
    required this.resume,
    required this.featured,
    this.onSwitchSource,
    this.onUninstall,
  });

  final PageStorageKey<Object> scrollKey;
  final LocalStore store;
  final DramaFeed feed;
  final List<Drama> Function() items;
  final Listenable watchedChanges;
  final SourceSite source;
  final double top;
  final ScrollController controller;
  final GlobalKey<PullRefreshState> refreshKey;
  final Future<void> Function() onRefresh;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama> onDetail;
  final ValueChanged<Drama> onPlay;
  final ValueChanged<Drama> onMore;
  final ValueChanged<double> onScroll;
  final bool selected;
  final bool slow;
  final String layout;
  final Widget? header;
  final int? Function(Drama)? rankOf;
  final WatchEntry? Function() resume;
  final Drama? Function() featured;
  final VoidCallback? onSwitchSource;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(context, constraints.maxWidth),
  );

  Widget _build(BuildContext context, double width) {
    final effectiveLayout = feed.layout.isNotEmpty
        ? feed.layout
        : feed.categoryMeta != null && feed.categoryMeta!.layout.isNotEmpty
        ? feed.categoryMeta!.layout
        : layout;
    final inset =
        cinePageInset(context) +
        math.max(0, (width - AppLayoutWidth.wideGrid) / 2);
    final bottom = ShellMetrics.bottomClearanceOf(context);
    final inactive = !selected;
    final skeleton = feed.items.isEmpty && (inactive || feed.loading && !slow);
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.vertical) {
          onScroll(notification.metrics.pixels);
        }
        return false;
      },
      child: AutoLoadMore(
        feed: inactive ? null : feed,
        child: PullRefresh(
          key: refreshKey,
          edgeOffset: top,
          onRefresh: onRefresh,
          child: CineShimmerScope(
            animate: selected && skeleton,
            child: CustomScrollView(
              key: scrollKey,
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: SizedBox(height: top + CineSpace.spaceXS),
                ),
                if (header != null)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      0,
                      inset,
                      CineSpace.spaceSM,
                    ),
                    sliver: SliverToBoxAdapter(child: header),
                  ),
                if (feed.note.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      0,
                      inset,
                      CineSpace.spaceSM,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: CineNotice(message: feed.note),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: ListenableBuilder(
                    listenable: store.historyListenable,
                    builder: (context, _) {
                      final watch = resume();
                      final drama = featured();
                      if (watch == null && drama == null) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: EdgeInsets.fromLTRB(
                          inset,
                          0,
                          inset,
                          CineSpace.spaceSM,
                        ),
                        child: _hero(context, watch, drama),
                      );
                    },
                  ),
                ),
                if (feed.warning.isNotEmpty && feed.items.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      0,
                      inset,
                      CineSpace.spaceSM,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: CineNotice(
                        message: feed.warning,
                        warning: true,
                        icon: Icons.warning_amber_rounded,
                      ),
                    ),
                  ),
                if (feed.items.isEmpty && !skeleton)
                  SliverPadding(
                    padding: EdgeInsets.only(bottom: bottom),
                    sliver: SliverFillRemaining(
                      hasScrollBody: false,
                      child: _status(),
                    ),
                  )
                else ...[
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: inset),
                    sliver: ListenableBuilder(
                      listenable: watchedChanges,
                      builder: (context, _) => CineDramaSliver(
                        store: store,
                        sourceId: source.id,
                        layout: effectiveLayout,
                        items: items(),
                        loading: skeleton,
                        rankOf: rankOf,
                        animateSkeleton: selected,
                        onOpen: onOpen,
                        onMore: onMore,
                      ),
                    ),
                  ),
                  if (feed.items.isNotEmpty)
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: inset),
                      sliver: SliverToBoxAdapter(
                        child: CineFeedFooter(feed: feed),
                      ),
                    ),
                  SliverToBoxAdapter(child: SizedBox(height: bottom)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _hero(BuildContext context, WatchEntry? watch, Drama? featured) {
    final drama = watch?.drama ?? featured!;
    final count = drama.episodes;
    final next = watch == null
        ? null
        : watch.episode + (watch.finished && watch.episode < count ? 1 : 0);
    final progress = watch == null || count <= 0
        ? null
        : (watch.episode -
                  (watch.finished ? 0 : 1) +
                  (watch.finished || watch.duration <= 0
                      ? 0
                      : (watch.position / watch.duration).clamp(0.0, 1.0))) /
              count;
    return ExploreHero(
      key: ValueKey((drama.id, watch != null)),
      drama: drama,
      kicker: watch == null ? tr('今日精选') : tr('继续观看'),
      meta: watch == null
          ? (count > 0 ? tr('共 {0} 集', [count]) : '')
          : tr('看到第 {0} 集', [watch.episode]),
      action: next == null ? tr('立即观看') : tr('继续第 {0} 集', [next]),
      progress: progress,
      onPlay: () => onPlay(drama),
      onDetail: () => onDetail(drama),
    );
  }

  Widget _status() {
    final error = feed.error.isNotEmpty;
    final uninstall = onUninstall;
    final switchSource = onSwitchSource;
    final switchAction = switchSource == null
        ? null
        : CineEmptyAction(
            label: tr('切换站源'),
            icon: Icons.public_rounded,
            onPressed: switchSource,
          );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        CineEmptyState(
          title: slow
              ? tr('仍在加载站源')
              : error
              ? tr('暂时无法加载')
              : tr('这里还没有剧'),
          description: slow
              ? tr('正在等待站源响应，请稍候。')
              : error
              ? feed.error
              : tr('换一个分类看看'),
          icon: slow
              ? Icons.hourglass_top_rounded
              : error
              ? Icons.cloud_off_rounded
              : Icons.inbox_outlined,
          primaryAction: slow
              ? switchAction
              : CineEmptyAction(
                  label: error ? tr('重试') : tr('刷新'),
                  icon: Icons.refresh_rounded,
                  onPressed: () => feed.reload(force: true),
                ),
          secondaryAction: !slow && error ? switchAction : null,
        ),
        if (!slow && error && uninstall != null)
          TextButton.icon(
            onPressed: uninstall,
            style: TextButton.styleFrom(minimumSize: const Size(44, 36)),
            icon: const Icon(Icons.delete_outline_rounded),
            label: Text(tr('卸载此站源')),
          ),
      ],
    );
  }
}
