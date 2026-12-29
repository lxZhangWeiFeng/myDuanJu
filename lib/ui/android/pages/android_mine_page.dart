import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../download_converter.dart';
import '../../../download_overview.dart';
import '../../../local_store.dart';
import '../../../merge_queue.dart';
import '../../../models.dart';
import '../../downloads/download_actions.dart';
import '../../settings/appearance_settings.dart';
import '../../theme/app_design.dart';
import '../../components/cine_browse.dart';
import '../../components/cine_cards.dart';
import '../../components/cine_collection.dart';
import '../../components/cine_library_poster.dart';
import '../../components/cine_pressable.dart';

class AndroidMinePage extends StatelessWidget {
  const AndroidMinePage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    required this.onUsers,
    required this.onHistory,
    required this.onDownloads,
    required this.onModules,
    required this.onSettings,
    required this.onDrama,
  });

  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final VoidCallback onUsers;
  final VoidCallback onHistory;
  final VoidCallback onDownloads;
  final VoidCallback onModules;
  final VoidCallback onSettings;
  final ValueChanged<Drama> onDrama;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      store.appearanceListenable,
      store.sessionListenable,
      store.historyListenable,
      store.sourceListenable,
      store.preferencesListenable,
    ]),
    builder: (context, _) => CinePageFrame(
      title: tr('我的'),
      body: (context, top, bottom, inset) => CineCollectionScroll(
        top: top,
        bottom: bottom,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 4, inset, 18),
            sliver: SliverList.list(
              children: [
                _profile(context),
                const SizedBox(height: 12),
                _dashboard(context),
                const SizedBox(height: 20),
                CineSectionHeader(
                  title: tr('最近观看'),
                  count: store.history.length,
                ),
              ],
            ),
          ),
          SliverToBoxAdapter(child: _filmstrip(context, inset)),
        ],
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
              CineFilterPill(label: tr('切换用户'), onPressed: onUsers),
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
              onTap: onDownloads,
            );
          },
        ),
      _MineEntry(
        icon: Icons.history_rounded,
        title: tr('观看记录'),
        value: tr('{0} 条观看记录', [store.history.length]),
        onTap: onHistory,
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
          onTap: onModules,
        ),
      _MineEntry(
        icon: Icons.settings_rounded,
        title: tr('应用设置'),
        value: theme,
        detail: tr('玻璃效果：{0}', [glass]),
        onTap: onSettings,
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final columns =
            isCinePadLayout(context, width: box.maxWidth) && box.maxWidth >= 780
            ? cards.length
            : 2;
        final width = (box.maxWidth - 8 * (columns - 1)) / columns;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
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
        child: CineNotice(message: tr('还没有观看记录'), icon: Icons.history_rounded),
      );
    }
    final width = isCinePadLayout(context) ? 128.0 : 108.0;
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
                onTap: onHistory,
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
          final watch = history[index];
          return SizedBox(
            width: width,
            child: CineLibraryPoster(
              drama: watch.drama,
              caption: cineWatchCaption(watch),
              progress: cineWatchProgress(watch),
              onTap: () => onDrama(watch.drama),
            ),
          );
        },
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
                    CineBadge(label: badge, tone: CineBadgeTone.update),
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
