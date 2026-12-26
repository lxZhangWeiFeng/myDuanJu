part of '../../downloads/downloaded_drama_page.dart';

extension _AndroidOfflinePresentation on _DownloadedDramaPageState {
  Widget _androidOfflineDrama(
    BuildContext context,
    DownloadedDrama? item,
    Set<String>? selection,
  ) {
    final drama = item?.drama ?? widget.drama;
    final updater = _updater!;
    final danmaku = SourceSite.byId(drama.source).danmaku;
    final ids = {
      for (final job in item?.episodes ?? const <DownloadJob>[]) job.id,
    };
    final all = selection != null && selection.length == ids.length;
    final canAct = selection?.isNotEmpty == true && !_busy;
    return CinePageFrame(
      title: drama.title,
      back: true,
      actions: [
        if (selection == null) ...[
          CineRoundAction(
            icon: Icons.playlist_add_rounded,
            label: tr('补齐缺集'),
            onPressed: updater.busy || _busy ? null : () => _fill(drama),
          ),
          CineRoundAction(
            icon: Icons.info_outline_rounded,
            label: tr('查看详情'),
            onPressed: () => _openDetail(drama),
          ),
          CineRoundAction(
            icon: Icons.check_box_outlined,
            label: tr('编辑'),
            onPressed: item == null || _busy
                ? null
                : () => _setAndroidSelection({}),
          ),
        ] else ...[
          CineRoundAction(
            icon: all ? Icons.deselect_rounded : Icons.select_all_rounded,
            label: all ? tr('取消全选') : tr('全选'),
            selected: all,
            onPressed: _busy || ids.isEmpty
                ? null
                : () => _setAndroidSelection(all ? {} : ids),
          ),
          CineRoundAction(
            icon: Icons.done_rounded,
            label: tr('完成'),
            onPressed: () => _setAndroidSelection(null),
          ),
        ],
      ],
      batch: selection == null || item == null
          ? null
          : CineBatchBar(
              label: tr('已选择 {0} 集', [selection.length]),
              actions: [
                CineFilterPill(
                  icon: Icons.merge_rounded,
                  label: tr('合并'),
                  onPressed: canAct && selection.length >= 2
                      ? () => _merge(item, selection)
                      : null,
                ),
                CineFilterPill(
                  icon: Icons.view_comfy_rounded,
                  label: tr('生成预览图'),
                  onPressed: canAct
                      ? () => _generatePreviews(item, selection)
                      : null,
                ),
                if (danmaku)
                  CineFilterPill(
                    icon: Icons.subtitles_outlined,
                    label: tr('缓存弹幕'),
                    onPressed: canAct
                        ? () => _cacheSelectedDanmaku(item, selection)
                        : null,
                  ),
                CineFilterPill(
                  icon: Icons.drive_folder_upload_outlined,
                  label: tr('导出到 Movies'),
                  onPressed: canAct ? () => _export(item, selection) : null,
                ),
                CineActionPill(
                  icon: Icons.delete_outline_rounded,
                  label: tr('删除'),
                  danger: true,
                  onPressed: canAct ? () => _remove(item, selection) : null,
                ),
              ],
            ),
      footer: DockedPlaybackBar(store: widget.store, bottomInset: true),
      body: (context, top, bottom, inset) {
        final waiting = updater.busy
            ? Padding(
                padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
                child: CineGroupedCard(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Text(
                          updater.status,
                          style: AndroidDesign.of(context).meta.copyWith(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                      CineFilterPill(
                        label: tr('停止'),
                        onPressed: updater.cancel,
                      ),
                    ],
                  ),
                ),
              )
            : null;
        if (item == null) {
          return CineCollectionScroll(
            top: top,
            bottom: bottom,
            slivers: [
              if (waiting != null) SliverToBoxAdapter(child: waiting),
              SliverToBoxAdapter(
                child: CineEmptyState(
                  title: tr('没有已下载的剧集'),
                  description: '',
                  icon: Icons.download_done_rounded,
                ),
              ),
            ],
          );
        }
        return _EpisodeList(
          header: [
            Padding(
              padding: EdgeInsets.fromLTRB(inset, top + 8, inset, 8),
              child: _OfflineDramaSummary(item: item, danmaku: danmaku),
            ),
            ?waiting,
          ],
          episodes: item.episodes,
          watched: widget.store.watched(drama.id)?.episode,
          selection: selection,
          inset: inset,
          bottomPadding: bottom,
          cineGlass: true,
          touch: true,
          onSelect: _setAndroidSelection,
          onPlay: (index) => _play(item, index),
        );
      },
    );
  }
}

class _OfflineDramaSummary extends StatelessWidget {
  const _OfflineDramaSummary({required this.item, required this.danmaku});
  final DownloadedDrama item;
  final bool danmaku;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final cached = item.episodes.where((job) => job.danmakuCached).length;
    return CineGroupedCard(
      borderRadius: BorderRadius.circular(CineRadius.radiusLG),
      padding: const EdgeInsets.all(12),
      child: Row(
        spacing: 12,
        children: [
          SizedBox(
            width: 72,
            height: 100,
            child: DramaCover(drama: item.drama, radius: 10, details: false),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                CineBadge(
                  label: SourceSite.byId(item.drama.source).name,
                  tone: CineBadgeTone.source,
                ),
                Text(
                  item.drama.title,
                  style: design.sectionTitle,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  tr('{0} 集 · {1}', [
                    item.episodes.length,
                    formatBytes(item.bytes),
                  ]),
                  style: design.meta,
                ),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    if (danmaku)
                      CineBadge(
                        label: tr('弹幕 {0}/{1}', [cached, item.episodes.length]),
                        icon: Icons.subtitles_outlined,
                      ),
                    if (item.pending > 0)
                      CineBadge(
                        label: tr('另有 {0} 集在下载中', [item.pending]),
                        icon: Icons.download_rounded,
                        tone: CineBadgeTone.accent,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AndroidOfflineEpisodeCard extends StatelessWidget {
  const _AndroidOfflineEpisodeCard({
    super.key,
    required this.job,
    required this.watching,
    required this.selected,
    required this.onTap,
    required this.onSelect,
  });
  final DownloadJob job;
  final bool watching;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final episode = job.episode;
    final title = episode.label;
    final meta = [
      if (watching) tr('看到这里'),
      if (job.actualQuality > 0) '${job.actualQuality}P',
      formatBytes(job.bytes),
      if (job.danmakuCached)
        job.danmakuCount > 0 ? tr('弹幕 {0}', [job.danmakuCount]) : tr('无弹幕'),
    ];
    return Semantics(
      onLongPress: onSelect,
      child: CinePressable(
        expand: true,
        checked: selected,
        haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
        semanticLabel: [title, if (episode.vip) 'VIP', ...meta].join(tr('，')),
        borderRadius: BorderRadius.circular(CineRadius.radiusMD),
        onTap: onTap,
        child: CineGroupedCard(
          padding: const EdgeInsets.all(8),
          color: watching || selected == true ? colors.primaryContainer : null,
          borderColor: selected == true ? colors.primary : null,
          child: Row(
            spacing: 6,
            children: [
              Icon(
                selected == null
                    ? Icons.play_circle_outline_rounded
                    : selected == true
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: watching || selected == true
                    ? colors.onPrimaryContainer
                    : design.textSecondary,
                size: 23,
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Row(
                      spacing: 4,
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: tabular(design.cardTitle).copyWith(
                              color: watching || selected == true
                                  ? colors.onPrimaryContainer
                                  : design.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (episode.vip)
                          const CineBadge(
                            label: 'VIP',
                            tone: CineBadgeTone.vip,
                          ),
                      ],
                    ),
                    Text(
                      meta.join(' · '),
                      style: design.meta.copyWith(
                        color: watching || selected == true
                            ? colors.onPrimaryContainer
                            : design.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _downloadProgressDialog(
  BuildContext context, {
  required String title,
  required ValueListenable<int> count,
  required int total,
  required String Function(int count) label,
  List<Widget> actions = const [],
}) {
  final android = isAndroidUi(context);
  final body = ValueListenableBuilder<int>(
    valueListenable: count,
    builder: (context, value, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Text(
          label(value),
          style: android ? tabular(AndroidDesign.of(context).body) : null,
        ),
        LinearProgressIndicator(value: value / total),
      ],
    ),
  );
  return PopScope(
    canPop: false,
    child: android
        ? CineDialogPanel(title: title, body: body, actions: actions)
        : AlertDialog(
            title: Text(title),
            content: body,
            actions: actions.isEmpty ? null : actions,
          ),
  );
}
