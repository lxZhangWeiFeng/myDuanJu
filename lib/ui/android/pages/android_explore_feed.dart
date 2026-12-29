import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../drama_feed.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../theme/android_design.dart';
import '../../theme/motion.dart';
import '../../widgets/cover_image.dart';
import '../../widgets/drama_grid.dart';
import '../../widgets/pull_refresh.dart';
import '../../widgets/translated_text.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_drama_sliver.dart';
import '../components/cine_poster_card.dart';
import '../shell/android_shell_metrics.dart';

class AndroidExploreFeed extends StatelessWidget {
  const AndroidExploreFeed({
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
    required this.onPlay,
    required this.onMore,
    required this.onScroll,
    required this.selected,
    this.slow = false,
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
  final ValueChanged<Drama> onPlay;
  final ValueChanged<Drama> onMore;
  final ValueChanged<double> onScroll;
  final bool selected;
  final bool slow;
  final int? Function(Drama)? rankOf;
  final WatchEntry? Function() resume;
  final Drama? Function() featured;
  final VoidCallback? onSwitchSource;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) {
    final inset = cinePageInset(context);
    final bottom = AndroidShellMetrics.bottomClearanceOf(context);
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
                        child: _hero(watch, drama),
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

  Widget _hero(WatchEntry? watch, Drama? drama) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: watch != null
            ? _ResumeHero(
                watch: watch,
                source: source.name,
                onPlay: () => onPlay(watch.drama),
              )
            : CineMagazineCard(
                drama: drama!,
                eyebrow: tr('今日精选'),
                onTap: () => onOpen(drama),
                onLongPress: () => onMore(drama),
                footerAction: FilledButton.icon(
                  onPressed: () => onPlay(drama),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(44, 36),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    iconSize: 18,
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(tr('立即观看')),
                ),
              ),
      ),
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

class _ResumeHero extends StatelessWidget {
  const _ResumeHero({
    required this.watch,
    required this.source,
    required this.onPlay,
  });

  final WatchEntry watch;
  final String source;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final drama = watch.drama;
    final total = drama.episodes;
    final fraction = watch.duration > 0
        ? (watch.position / watch.duration).clamp(0.0, 1.0)
        : (watch.finished ? 1.0 : 0.0);
    final progress = total > 0
        ? ((watch.episode - 1 + fraction) / total).clamp(0.0, 1.0)
        : fraction;
    final line = total > 0
        ? tr('看到第 {0} 集 · 共 {1} 集', [watch.episode, total])
        : tr('看到第 {0} 集', [watch.episode]);
    final cta = tr('续播');
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusLG));
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final scaler = MediaQuery.textScalerOf(context);
        final metaLine = scaler.scale(11.5) * 1.3;
        final minimum =
            36 +
            scaler.scale(10) * 1.2 +
            2 * scaler.scale(18.5) * 1.22 +
            metaLine +
            math.max(48.0, 2 * metaLine + 11);
        final height = math.max(width * 9.5 / 16, minimum);
        return ClipRRect(
          borderRadius: radius,
          child: SizedBox(
            width: width,
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeSemantics(
                  child: DramaCover(
                    drama: drama,
                    radius: 0,
                    details: false,
                    exploreBlur: true,
                    adaptiveDecode: true,
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x66000000),
                        Color(0x12000000),
                        Color(0x73000000),
                        Color(0xE8000000),
                      ],
                      stops: [0, .24, .52, 1],
                    ),
                  ),
                ),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onPlay, excludeFromSemantics: true),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CineBadge(
                        label: '${tr('继续观看')} · $source',
                        icon: Icons.history_rounded,
                        tone: CineBadgeTone.source,
                      ),
                      const Spacer(),
                      IgnorePointer(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              drama.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: design.pageTitle.copyWith(
                                color: Colors.white,
                              ),
                            ),
                            TranslatedText(
                              drama.title,
                              style: design.meta.copyWith(
                                color: Colors.white70,
                              ),
                              maxLines: 1,
                            ),
                          ],
                        ),
                      ),
                      Row(
                        spacing: CineSpace.spaceSM,
                        children: [
                          Expanded(
                            child: IgnorePointer(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 7,
                                children: [
                                  Text(
                                    line,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: tabular(
                                      design.meta,
                                    ).copyWith(color: Colors.white),
                                  ),
                                  TweenAnimationBuilder<double>(
                                    tween: Tween(
                                      begin: Motion.reduced(context)
                                          ? progress
                                          : 0.0,
                                      end: progress,
                                    ),
                                    duration: Motion.of(context, Motion.medium),
                                    curve: Motion.standard,
                                    builder: (context, amount, _) =>
                                        LinearProgressIndicator(
                                          value: amount,
                                          semanticsLabel: tr('观看进度'),
                                          color: colors.primaryContainer,
                                          backgroundColor: const Color(
                                            0x55FFFFFF,
                                          ),
                                          stopIndicatorColor:
                                              Colors.transparent,
                                          borderRadius: cinePillRadius,
                                          minHeight: 4,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: width * .42),
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(44, 36),
                                iconSize: 18,
                                textStyle: design.cardTitle.copyWith(
                                  fontSize: 13,
                                ),
                                backgroundColor: colors.primaryContainer,
                                foregroundColor: colors.onPrimaryContainer,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                              ),
                              onPressed: onPlay,
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(
                                cta,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
