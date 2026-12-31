import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_details.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../detail/detail_copy_dialog.dart';
import '../detail/detail_landscape_hero.dart';
import '../detail/season_strip.dart';
import '../player/docked_playback_bar.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/follow_button.dart';
import '../widgets/pull_refresh.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/glass_surface.dart';
import '../shell/shell_metrics.dart';
import 'detail_stage.dart';
import 'episode_console.dart';
import 'poster_glow.dart';
import '../components/cine_quick_sheets.dart';

enum _DetailAction { manageFollows, copyDetails, aggregate }

class CinemaDetailView extends StatefulWidget {
  const CinemaDetailView({
    super.key,
    required this.details,
    required this.store,
    required this.canDownload,
    required this.canSearchTags,
    required this.onRefresh,
    required this.onRoutes,
    required this.onEpisode,
    required this.onSeason,
    required this.onSearchTag,
    this.onPlay,
    this.onDownload,
    this.onAggregateSearch,
    this.onManageFollows,
    this.onLogin,
  });

  final DramaDetails details;
  final LocalStore store;
  final bool canDownload;
  final bool canSearchTags;
  final Future<void> Function() onRefresh;
  final VoidCallback onRoutes;
  final ValueChanged<int> onEpisode;
  final ValueChanged<DramaSeason> onSeason;
  final ValueChanged<String> onSearchTag;
  final VoidCallback? onPlay;
  final VoidCallback? onDownload;
  final VoidCallback? onAggregateSearch;
  final VoidCallback? onManageFollows;
  final VoidCallback? onLogin;

  @override
  State<CinemaDetailView> createState() => _CinemaDetailViewState();
}

class _CinemaDetailViewState extends State<CinemaDetailView> {
  final _scroll = ScrollController();
  static const _toolbarHeight = 48.0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateGlassScroll);
  }

  void _updateGlassScroll() {
    final offset = _scroll.positions.length == 1 ? _scroll.offset : 0.0;
    final glass = offset.clamp(0.0, 36.0).toDouble();
    if (_glassOffset.value != glass) _glassOffset.value = glass;
    final titleProgress = ((offset - 36.0) / 80.0).clamp(0.0, 1.0).toDouble();
    if (_titleProgress.value != titleProgress) {
      _titleProgress.value = titleProgress;
    }
  }

  final _glassOffset = ValueNotifier(0.0);
  final _titleProgress = ValueNotifier(0.0);

  @override
  void dispose() {
    _scroll.removeListener(_updateGlassScroll);
    _glassOffset.dispose();
    _titleProgress.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _more() async {
    final details = widget.details;
    if (!details.allowed) return;
    final drama = details.drama;
    final store = widget.store;
    final action = await showGlassBottomSheet<_DetailAction>(
      context: context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
      builder: (panel) => ListenableBuilder(
        listenable: Listenable.merge([
          store.sessionListenable,
          store.sourceListenable,
          store.followListenable,
        ]),
        builder: (context, _) {
          final allowed =
              mounted && details.allowed && details.drama.id == drama.id;
          if (!allowed) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(tr('当前用户没有此操作权限')),
            );
          }
          return CineDramaSheet(
            drama: drama,
            title: tr('更多操作'),
            items: [
              if (store.canManageOtherFollows && widget.onManageFollows != null)
                CineMenuItem(
                  icon: Icons.group_add_outlined,
                  label: tr('为其他用户追剧'),
                  onPressed: () =>
                      Navigator.pop(panel, _DetailAction.manageFollows),
                ),
              CineMenuItem(
                icon: Icons.copy_rounded,
                label: tr('复制文案'),
                onPressed: () =>
                    Navigator.pop(panel, _DetailAction.copyDetails),
              ),
              if (store.canBrowse &&
                  store.sources.length > 1 &&
                  widget.onAggregateSearch != null)
                CineMenuItem(
                  icon: Icons.travel_explore_rounded,
                  label: tr('跨站源搜索此剧'),
                  onPressed: () =>
                      Navigator.pop(panel, _DetailAction.aggregate),
                ),
            ],
          );
        },
      ),
    );
    if (action == null ||
        !mounted ||
        !details.allowed ||
        details.drama.id != drama.id) {
      return;
    }
    switch (action) {
      case _DetailAction.manageFollows:
        if (widget.store.canManageOtherFollows) widget.onManageFollows?.call();
      case _DetailAction.copyDetails:
        await copySelectedDramaText(context, details);
      case _DetailAction.aggregate:
        if (widget.store.canBrowse && widget.store.sources.length > 1) {
          widget.onAggregateSearch?.call();
        }
    }
  }

  @override
  Widget build(BuildContext context) => CoverAspectBuilder(
    drama: widget.details.drama,
    builder: (context, ratio) => LayoutBuilder(
      builder: (context, constraints) =>
          _page(context, constraints.maxWidth, ratio),
    ),
  );

  Widget _page(BuildContext context, double width, double ratio) {
    final details = widget.details;
    final design = AppDesign.of(context);
    final inset = cinePageInset(context);
    final toolbar = math.max(
      _toolbarHeight,
      MediaQuery.textScalerOf(context).scale(18.5) * 1.22 + 12,
    );
    final padding = MediaQuery.paddingOf(context);
    final height = MediaQuery.sizeOf(context).height;
    final immersive =
        details.allowed &&
            DetailLandscapeLayout.supportsViewport(width, height) &&
            width - padding.horizontal - 2 * inset <
                DetailStage.landscapeInlineWidth &&
            CoverAspectCache.classify(ratio) == CoverOrientation.landscape
        ? DetailLandscapeLayout(
            width: width - padding.horizontal,
            screenHeight: height - padding.bottom,
            ratio: ratio,
            statusBarHeight: padding.top,
            toolbarHeight: toolbar,
            titleHeight: math.max(
              44.0,
              DetailLandscapeLayout.measureTitleHeight(
                context,
                details.drama.title,
                design.displayTitle,
                width: width - padding.horizontal - 2 * inset,
                maxLines: 5,
              ),
            ),
          )
        : null;
    final top = immersive == null ? padding.top + toolbar : 0.0;
    final inShell = ShellMetrics.maybeOf(context) != null;
    final good = details.allowed;
    final back = CineRoundAction(
      icon: Icons.arrow_back_rounded,
      label: MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: () => Navigator.maybePop(context),
    );
    final actions = [
      if (good) ...[
        CineRoundAction(
          icon: Icons.swap_horiz_rounded,
          label: tr('线路与换源'),
          onPressed: widget.onRoutes,
        ),
        CineRoundAction(
          icon: Icons.refresh_rounded,
          label: tr('刷新'),
          onPressed: details.loading ? null : widget.onRefresh,
        ),
        CineRoundAction(
          icon: Icons.more_horiz_rounded,
          label: tr('更多操作'),
          onPressed: _more,
        ),
      ],
    ];
    return Scaffold(
      backgroundColor: design.canvas,
      appBar: immersive == null
          ? null
          : DetailLandscapeToolbar(
              layout: immersive,
              scroll: _scroll,
              title: details.drama.title,
              leading: back,
              actions: actions,
              inset: inset,
            ),
      extendBody: true,
      bottomNavigationBar: !good || inShell
          ? null
          : DockedPlaybackBar(store: widget.store, bottomInset: true),
      body: Stack(
        fit: StackFit.expand,
        children: [
          SafeArea(
            left: immersive == null,
            right: immersive == null,
            top: false,
            bottom: false,
            child: Builder(
              builder: (context) => good
                  ? _content(
                      context,
                      width - padding.horizontal,
                      top,
                      inset,
                      ratio,
                      immersive,
                    )
                  : CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.only(
                            top: top,
                            bottom: ShellMetrics.bottomClearanceOf(context),
                          ),
                          sliver: SliverFillRemaining(
                            hasScrollBody: false,
                            child: CineEmptyState(
                              icon: Icons.lock_outline_rounded,
                              title: tr('当前用户无权访问'),
                              description: tr('请返回剧库后重新选择。'),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          if (immersive == null)
            PositionedDirectional(
              top: 0,
              start: 0,
              end: 0,
              child: CineGlassAppBar(
                title: good
                    ? ValueListenableBuilder<double>(
                        valueListenable: _titleProgress,
                        builder: (context, progress, _) {
                          final opacity = Motion.reduced(context)
                              ? (progress > .5 ? 1.0 : 0.0)
                              : Curves.easeOut.transform(progress);
                          return ExcludeSemantics(
                            excluding: opacity < .5,
                            child: Opacity(
                              opacity: opacity,
                              child: Semantics(
                                header: true,
                                child: Text(
                                  details.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          );
                        },
                      )
                    : const SizedBox.shrink(),
                leading: back,
                actions: actions,
                scrollOffsetListenable: _glassOffset,
                tierOverride: good
                    ? GlassTier.tintedGlass
                    : cinePageGlassTier(context),
                toolbarHeight: toolbar,
                horizontalPadding: inset,
              ),
            ),
        ],
      ),
    );
  }

  Widget _content(
    BuildContext context,
    double width,
    double top,
    double inset,
    double ratio,
    DetailLandscapeLayout? immersive,
  ) {
    final details = widget.details;
    final drama = details.drama;
    final bottom = ShellMetrics.bottomClearanceOf(context);
    final watch = details.watch;
    final reduce = Motion.reduced(context);
    final showGlow =
        !MediaQuery.highContrastOf(context) &&
        AppDesign.of(context).glassTier != GlassTier.accessibleSolid &&
        !(CoverBlurScope.of(context)?.blurs(drama, explore: false) ?? false);
    final safe = immersive == null
        ? EdgeInsets.zero
        : MediaQuery.paddingOf(context);
    final coverTag = 'cine-detail:${identityHashCode(this)}:${drama.id}';
    final wide =
        immersive == null &&
        AppScope.formFactorOf(context) != FormFactor.phone &&
        math.min(width, AppLayoutWidth.wideGrid) - inset * 2 >=
            390 + CineSpace.spaceXL + 420;
    Widget block(Widget child) => SliverToBoxAdapter(
      child: _centered(inset, CineSpace.spaceXL, child, safe: safe),
    );
    final stage = DetailStage(
      drama: drama,
      count: details.episodes.isNotEmpty
          ? details.episodes.length
          : drama.episodes,
      watch: watch,
      resuming: watch != null && details.episodes.isNotEmpty
          ? details.episodes[details.resumeIndex].number
          : null,
      followed: widget.store.isFavorite(drama.id),
      canDownload: widget.canDownload,
      canSearchTags: widget.canSearchTags,
      coverTag: coverTag,
      coverRatio: ratio,
      landscapeLayout: immersive == null
          ? null
          : (heading, info) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CineSpace.spaceXS,
              children: [
                DetailLandscapeHero(
                  drama: drama,
                  layout: immersive,
                  scroll: _scroll,
                  canvas: AppDesign.of(context).canvas,
                  heroTag: coverTag,
                  title: Padding(
                    padding: EdgeInsets.only(
                      left: inset + safe.left,
                      right: inset + safe.right,
                    ),
                    child: SizedBox(width: double.infinity, child: heading),
                  ),
                ),
                _centered(inset, 0, info, safe: safe),
              ],
            ),
      onPlay: widget.onPlay,
      onDownload: widget.onDownload,
      onFollow: () => toggleFollow(context, widget.store, drama),
      onSearchTag: widget.onSearchTag,
    );
    if (wide) {
      return _wideContent(
        context,
        top: top,
        inset: inset,
        stage: stage,
        showGlow: showGlow,
        reduce: reduce,
      );
    }
    return PullRefresh(
      onRefresh: widget.onRefresh,
      edgeOffset: top,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: immersive != null
                ? stage
                : ClipRect(
                    child: Stack(
                      children: [
                        if (showGlow)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ExcludeSemantics(
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: SizedBox(
                                    width: double.infinity,
                                    height: top + 330,
                                    child: ListenableBuilder(
                                      listenable: _scroll,
                                      child: PosterGlow(
                                        drama: drama,
                                        background: AppDesign.of(
                                          context,
                                        ).canvas,
                                      ),
                                      builder: (context, child) {
                                        final offset =
                                            _scroll.positions.length == 1
                                            ? _scroll.offset
                                            : 0.0;
                                        return Transform.translate(
                                          offset: Offset(
                                            0,
                                            reduce
                                                ? 0
                                                : (offset * .12).clamp(
                                                    0.0,
                                                    30.0,
                                                  ),
                                          ),
                                          child: child,
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        _centered(inset, top + 10, stage),
                      ],
                    ),
                  ),
          ),
          if (details.warning.isNotEmpty)
            block(
              CineNotice(
                message: details.warning,
                warning: true,
                icon: Icons.warning_amber_rounded,
              ),
            ),
          if (drama.description.trim().isNotEmpty)
            block(
              DetailSynopsis(
                key: ValueKey(drama.id),
                synopsis: drama.description,
              ),
            ),
          if (details.seasons.isNotEmpty)
            block(
              SeasonStrip(
                seasons: details.seasons,
                current: drama.id,
                store: widget.store,
                metaSize: 12,
                tagSize: 12,
                sectionSize: 17,
                currentStatus: tr('正在浏览'),
                collapsed: false,
                onSelected: widget.onSeason,
              ),
            ),
          if (details.episodes.isEmpty)
            block(details.loading ? const EpisodePlaceholder() : _error())
          else ...[
            if (details.error case final message?)
              block(
                CineNotice(
                  message: message,
                  warning: true,
                  icon: Icons.warning_amber_rounded,
                ),
              ),
            if (widget.onLogin case final login?)
              block(
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: CineFilterPill(
                    label: tr('去登录'),
                    icon: Icons.login_rounded,
                    onPressed: login,
                  ),
                ),
              ),
            block(
              EpisodeConsole(
                key: ValueKey(drama.id),
                details: details,
                group: details.group,
                onPlay: widget.onEpisode,
              ),
            ),
          ],
          SliverToBoxAdapter(child: SizedBox(height: bottom)),
        ],
      ),
    );
  }

  Widget _wideContent(
    BuildContext context, {
    required double top,
    required double inset,
    required Widget stage,
    required bool showGlow,
    required bool reduce,
  }) {
    final details = widget.details;
    final drama = details.drama;
    final bottom = ShellMetrics.bottomClearanceOf(context);
    final design = AppDesign.of(context);
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CineSpace.spaceLG,
      children: [
        stage,
        if (details.warning.isNotEmpty)
          CineNotice(
            message: details.warning,
            warning: true,
            icon: Icons.warning_amber_rounded,
          ),
        if (drama.description.trim().isNotEmpty)
          DetailSynopsis(key: ValueKey(drama.id), synopsis: drama.description),
      ],
    );
    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CineSpace.spaceLG,
      children: [
        if (details.seasons.isNotEmpty)
          SeasonStrip(
            seasons: details.seasons,
            current: drama.id,
            store: widget.store,
            metaSize: 12,
            tagSize: 12,
            sectionSize: 17,
            currentStatus: tr('正在浏览'),
            collapsed: false,
            onSelected: widget.onSeason,
          ),
        if (details.episodes.isEmpty)
          details.loading ? const EpisodePlaceholder() : _error()
        else ...[
          if (details.error case final message?)
            CineNotice(
              message: message,
              warning: true,
              icon: Icons.warning_amber_rounded,
            ),
          if (widget.onLogin case final login?)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: CineFilterPill(
                label: tr('去登录'),
                icon: Icons.login_rounded,
                onPressed: login,
              ),
            ),
          EpisodeConsole(
            key: ValueKey(drama.id),
            details: details,
            group: details.group,
            onPlay: widget.onEpisode,
          ),
        ],
      ],
    );
    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppLayoutWidth.wideGrid),
        child: Padding(
          padding: EdgeInsets.fromLTRB(inset, top + 10, inset, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CineSpace.spaceXL,
            children: [
              SizedBox(width: 390, child: left),
              Expanded(child: right),
            ],
          ),
        ),
      ),
    );
    return PullRefresh(
      onRefresh: widget.onRefresh,
      edgeOffset: top,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Stack(
              children: [
                if (showGlow)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: top + 380,
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: ListenableBuilder(
                          listenable: _scroll,
                          child: PosterGlow(
                            drama: drama,
                            background: design.canvas,
                          ),
                          builder: (context, child) {
                            final offset = _scroll.positions.length == 1
                                ? _scroll.offset
                                : 0.0;
                            return Transform.translate(
                              offset: Offset(
                                0,
                                reduce ? 0 : (offset * .12).clamp(0.0, 30.0),
                              ),
                              child: child,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                content,
              ],
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: bottom)),
        ],
      ),
    );
  }

  Widget _centered(
    double inset,
    double top,
    Widget child, {
    EdgeInsets safe = EdgeInsets.zero,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(inset + safe.left, top, inset + safe.right, 0),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppLayoutWidth.wideContent),
        child: child,
      ),
    ),
  );

  Widget _error() {
    final details = widget.details;
    final login = widget.onLogin;
    final unavailable = details.errorCode == 'source_unavailable';
    final retry = CineEmptyAction(
      label: tr('重试'),
      onPressed: widget.onRefresh,
      icon: Icons.refresh_rounded,
    );
    return CineEmptyState(
      title: unavailable
          ? tr('剧集已下架或不存在')
          : details.error != null
          ? tr('剧集信息暂时不可用')
          : tr('暂时没有可播放的集数'),
      description: unavailable
          ? tr('该剧集可能已被下架或删除。')
          : details.error ?? tr('可以更新剧集信息后重试。'),
      icon: login == null
          ? Icons.error_outline_rounded
          : Icons.lock_outline_rounded,
      primaryAction: unavailable
          ? null
          : login == null
          ? retry
          : CineEmptyAction(
              label: tr('去登录'),
              onPressed: login,
              icon: Icons.login_rounded,
            ),
      secondaryAction: login == null ? null : retry,
    );
  }
}
