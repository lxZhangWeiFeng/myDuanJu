import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_library_poster.dart';
import '../components/cine_pressable.dart';
import '../downloads/download_actions.dart';
import '../settings/appearance_settings.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../downloads/downloads_page.dart';
import '../history/history_page.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../settings/settings_page.dart';
import '../theme/app_design.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';

class MinePage extends StatelessWidget {
  const MinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      store.appearanceListenable,
      store.sessionListenable,
      store.historyListenable,
      store.sourceListenable,
      store.preferencesListenable,
    ]),
    builder: (context, _) =>
        AppScope.formFactorOf(context) == FormFactor.television
        ? Scaffold(body: SafeArea(bottom: false, child: _television(context)))
        : CinePageFrame(title: tr('我的'), body: _collection),
  );

  void _openHistory(BuildContext context) =>
      openPage<void>(context, (_) => HistoryPage(store: store));

  void _openDownloads(BuildContext context) => openPage<void>(
    context,
    (_) => DownloadsPage(
      store: store,
      downloads: downloads,
      converter: converter,
      merges: merges,
    ),
  );

  void _openModules(BuildContext context) =>
      openPage<void>(context, (_) => ModulesPage(store: store));

  void _openSettings(BuildContext context) =>
      openPage<void>(context, (_) => SettingsPage(store: store));

  Widget _collection(
    BuildContext context,
    double top,
    double bottom,
    double inset,
  ) {
    final profile = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [_profile(context), _dashboard(context)],
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (!AppBreakpoints.isWide(box.maxWidth)) {
          return CineCollectionScroll(
            primary: true,
            top: top,
            bottom: bottom,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 4, inset, 12),
                sliver: SliverList.list(
                  children: [
                    profile,
                    const SizedBox(height: 20),
                    CineSectionHeader(
                      title: tr('最近观看'),
                      count: store.history.length,
                      actionLabel: tr('全部'),
                      onAction: () => _openHistory(context),
                    ),
                  ],
                ),
              ),
              if (desktopPlatform && store.history.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: _historyGrid(store.history.take(24).toList()),
                )
              else
                SliverToBoxAdapter(child: _filmstrip(context, inset)),
            ],
          );
        }
        final history = store.history.take(24).toList();
        final profileWidth = (box.maxWidth - 2 * inset - 264).clamp(
          300.0,
          390.0,
        );
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 24,
            children: [
              SizedBox(
                width: profileWidth,
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (_) => true,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (_) => true,
                    child: CineCollectionScroll(
                      key: const PageStorageKey('mine-profile'),
                      primary: false,
                      top: top,
                      bottom: bottom,
                      slivers: [SliverToBoxAdapter(child: profile)],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: CineCollectionScroll(
                  key: const PageStorageKey('mine-recent'),
                  primary: true,
                  top: top,
                  bottom: bottom,
                  slivers: [
                    SliverToBoxAdapter(
                      child: CineSectionHeader(
                        title: tr('最近观看'),
                        count: store.history.length,
                        actionLabel: tr('全部'),
                        onAction: () => _openHistory(context),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                    if (history.isEmpty)
                      SliverToBoxAdapter(child: _emptyRecent())
                    else
                      _historyGrid(history),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _historyGrid(List<WatchEntry> history) => SliverLayoutBuilder(
    builder: (context, constraints) => SliverGrid.builder(
      gridDelegate: CineLibraryPoster.gridDelegate(
        context,
        constraints.crossAxisExtent,
        minColumns: 2,
      ),
      itemCount: history.length,
      itemBuilder: (context, index) =>
          _recentPoster(context, history[index], showSource: true),
    ),
  );

  Widget _emptyRecent() =>
      CineNotice(message: tr('还没有观看记录'), icon: Icons.history_rounded);

  Widget _recentPoster(
    BuildContext context,
    WatchEntry watch, {
    bool showSource = false,
  }) => CineLibraryPoster(
    key: ValueKey(watch.drama.id),
    drama: watch.drama,
    caption: cineWatchCaption(watch),
    meta: showSource ? SourceSite.byId(watch.drama.source).name : null,
    progress: cineWatchProgress(watch),
    onTap: () => openPage<void>(
      context,
      (_) => DetailPage(
        store: store,
        drama: watch.drama,
        autoplay: watch.drama.opensDirectPlay,
        directPlay: watch.drama.opensDirectPlay,
      ),
    ),
  );

  Widget _profile(BuildContext context) {
    final profile = store.profile;
    final name = profile.name.trim();
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    return CineGroupedCard(
      padding: EdgeInsets.zero,
      borderRadius: BorderRadius.circular(CineRadius.radiusLG),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.primaryContainer.withValues(alpha: .64),
              design.surfaceCard,
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            spacing: 10,
            children: [
              CircleAvatar(
                radius: 25,
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                child: name.isEmpty
                    ? const Icon(Icons.person_rounded)
                    : Text(
                        name.characters.first,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 20,
                        ),
                      ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 5,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        profile.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: design.pageTitle,
                      ),
                    ),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        CineBadge(
                          label: profile.admin ? tr('管理员') : tr('普通用户'),
                          tone: CineBadgeTone.accent,
                        ),
                        if (store.incognitoBrowse != 'off')
                          CineBadge(
                            label: tr('无痕浏览'),
                            icon: Icons.visibility_off_outlined,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Flexible(
                child: CineFilterPill(
                  label: tr('切换用户'),
                  onPressed: () => openUsers(context, store),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboard(BuildContext context) {
    final theme = themeModes[store.themeMode] ?? themeModes['system']!;
    final glass = glassEffectLabel(store);
    final cards = [
      if (store.canDownload)
        ListenableBuilder(
          listenable: Listenable.merge([downloads, converter, merges]),
          builder: (context, _) {
            final active = downloads.jobs
                .where(
                  (job) =>
                      job.active ||
                      job.converting ||
                      converter.progressOf(job.id) != null,
                )
                .length;
            return _MineEntry(
              icon: Icons.download_rounded,
              title: tr('下载中心'),
              value: tr('下载中 {0} · 已完成 {1}', [active, downloads.completed]),
              detail: formatBytes(downloads.completedBytes),
              badge: active + merges.active > 0
                  ? '${active + merges.active}'
                  : null,
              onTap: () => _openDownloads(context),
            );
          },
        ),
      _MineEntry(
        icon: Icons.history_rounded,
        title: tr('观看记录'),
        value: tr('{0} 条观看记录', [store.history.length]),
        onTap: () => _openHistory(context),
      ),
      if (store.profile.admin)
        _MineEntry(
          icon: Icons.extension_rounded,
          title: tr('站源模块'),
          value: tr('已启用 {0} 个站源', [
            SourceSite.values
                .where((site) => store.sourceEnabled(site.id))
                .length,
          ]),
          onTap: () => _openModules(context),
        ),
      _MineEntry(
        icon: Icons.settings_rounded,
        title: tr('应用设置'),
        value: theme,
        detail: tr('玻璃效果：{0}', [glass]),
        onTap: () => _openSettings(context),
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final width = (box.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }

  Widget _filmstrip(BuildContext context, double inset) {
    final history = store.history.take(20).toList();
    if (history.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: inset),
        child: _emptyRecent(),
      );
    }
    final width = isCompactUi(context) ? 108.0 : 128.0;
    return SizedBox(
      height: CineLibraryPoster.extentFor(context, width),
      child: ListView.separated(
        padding: EdgeInsets.symmetric(horizontal: inset),
        scrollDirection: Axis.horizontal,
        itemCount: history.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          if (index == history.length) {
            return SizedBox(
              width: width,
              child: CinePressable(
                expand: true,
                onTap: () => _openHistory(context),
                child: CineGroupedCard(
                  padding: const EdgeInsets.all(8),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        const Icon(Icons.arrow_forward_rounded),
                        Text(
                          tr('查看全部'),
                          textAlign: TextAlign.center,
                          style: AppDesign.of(context).cardTitle,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }
          return SizedBox(
            width: width,
            child: _recentPoster(context, history[index]),
          );
        },
      ),
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: total > 0 && entry.episode >= total && entry.finished
          ? tr('已看完')
          : tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      onTap: () => openPage<void>(
        context,
        (_) => DetailPage(
          store: store,
          drama: drama,
          autoplay: drama.opensDirectPlay,
          directPlay: drama.opensDirectPlay,
        ),
      ),
    );
  }

  Widget _television(BuildContext context) {
    const columns = 7;
    const gap = 20.0;
    const padding = EdgeInsets.fromLTRB(
      televisionInset,
      14,
      televisionInset,
      27,
    );
    final history = store.history;
    final recent = history.take(columns - 1).toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        final tile =
            (constraints.maxWidth - padding.horizontal - gap * (columns - 1)) /
            columns;
        final page = SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight - padding.vertical,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 22,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        tr('最近观看'),
                        style: AppDesign.of(context).pageTitle,
                      ),
                    ),
                    if (recent.isEmpty)
                      const _EmptyHistory(height: 200)
                    else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap,
                        children: [
                          for (final (index, entry) in recent.indexed)
                            _poster(
                              context,
                              entry,
                              tile,
                              focusNode: index == 0 ? entryFocus : null,
                            ),
                          SizedBox(
                            width: tile,
                            child: _AllHistoryTile(
                              count: history.length,
                              onTap: () => _openHistory(context),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                Row(
                  spacing: 20,
                  children: [
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.person_rounded,
                        primary: true,
                        focusNode: recent.isEmpty ? entryFocus : null,
                        title: store.profile.name,
                        subtitle: tr('{0} · 切换用户', [
                          store.profile.admin ? tr('管理员') : tr('普通用户'),
                        ]),
                        onTap: () => openUsers(context, store),
                      ),
                    ),
                    if (store.profile.admin)
                      Expanded(
                        child: _TelevisionEntry(
                          icon: Icons.extension_outlined,
                          title: tr('模块'),
                          subtitle: tr('安装与管理站源模块'),
                          onTap: () => _openModules(context),
                        ),
                      ),
                    Expanded(
                      child: _TelevisionEntry(
                        icon: Icons.settings_outlined,
                        title: tr('设置'),
                        subtitle: tr('外观、播放、站源与网络'),
                        onTap: () => _openSettings(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
        return Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyUpEvent ||
                event.logicalKey != LogicalKeyboardKey.arrowUp) {
              return KeyEventResult.ignored;
            }
            final moved = FocusManager.instance.primaryFocus?.focusInDirection(
              TraversalDirection.up,
            );
            if (moved != true) onExitUp();
            return KeyEventResult.handled;
          },
          child: page,
        );
      },
    );
  }
}

class _AllHistoryTile extends StatelessWidget {
  const _AllHistoryTile({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: CineRadius.radiusControl,
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(CineRadius.radiusControl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AspectRatio(
            aspectRatio: 2 / 3,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 10),
                Text(tr('全部'), style: AppDesign.of(context).cardTitle),
                const SizedBox(height: 2),
                Text(
                  tr('{0} 部', [count]),
                  style: AppDesign.of(
                    context,
                  ).meta.copyWith(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TelevisionEntry extends StatelessWidget {
  const _TelevisionEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.focusNode,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool primary;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FocusRing(
      radius: CineRadius.radiusPanel,
      scale: 1,
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(CineRadius.radiusPanel),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: SizedBox(
            height: 84,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                spacing: 16,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary
                          ? colors.primaryContainer
                          : colors.secondaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: primary ? 26 : 24,
                      color: primary
                          ? colors.onPrimaryContainer
                          : colors.onSecondaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 2,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppDesign.of(context).sectionTitle,
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppDesign.of(
                            context,
                          ).body.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(CineRadius.radiusPanel),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(Icons.history_rounded, size: 32, color: colors.onSurfaceVariant),
          Text(
            tr('还没有观看记录'),
            style: AppDesign.of(
              context,
            ).body.copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _MineEntry extends StatelessWidget {
  const _MineEntry({
    required this.icon,
    required this.title,
    required this.value,
    required this.onTap,
    this.detail,
    this.badge,
  });
  final IconData icon;
  final String title;
  final String value;
  final String? detail;
  final String? badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return CinePressable(
      expand: true,
      borderRadius: BorderRadius.circular(CineRadius.radiusLG),
      semanticLabel: [
        title,
        value,
        ?detail,
        if (badge case final badge?) tr('{0} 个进行中', [badge]),
      ].join(tr('，')),
      onTap: onTap,
      child: CineGroupedCard(
        padding: const EdgeInsets.all(10),
        borderRadius: BorderRadius.circular(CineRadius.radiusLG),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 103),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      icon,
                      size: CineIconSize.md,
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                  if (badge case final badge?)
                    Flexible(
                      child: CineBadge(
                        label: badge,
                        tone: CineBadgeTone.update,
                      ),
                    ),
                ],
              ),
              Text(
                title,
                style: design.cardTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                [value, ?detail].join(' · '),
                style: design.meta,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
