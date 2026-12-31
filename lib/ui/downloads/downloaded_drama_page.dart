import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_collections.dart';
import '../../download_export.dart';
import '../../download_merge.dart';
import '../../local_seek_preview.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../media_pipeline.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../components/cine_poster_card.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/docked_playback_bar.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../shell/app_shell.dart';
import '../shell/shell_metrics.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/motion/motion_widgets.dart';
import 'download_actions.dart';
import 'merge_actions.dart';

class DownloadedDramaPage extends StatefulWidget {
  const DownloadedDramaPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.merges,
    required this.drama,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final MergeQueue merges;
  final Drama drama;

  @override
  State<DownloadedDramaPage> createState() => _DownloadedDramaPageState();
}

class _DownloadedDramaPageState extends State<DownloadedDramaPage> {
  DownloadCollectionUpdater? _updater;
  LocalPreviewGenerator? _previewGenerator;
  Set<String>? _selection;
  bool _busy = false;
  bool _playing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updater ??= DownloadCollectionUpdater(
      AppScope.of(context).repository,
      widget.store,
    );
  }

  @override
  void dispose() {
    _previewGenerator?.cancel();
    _updater?.dispose();
    super.dispose();
  }

  void _setSelection(Set<String>? ids) => setState(() => _selection = ids);

  Future<void> _fill(Drama drama) async {
    final updater = _updater!;
    final inspection = updater.inspect(drama, widget.downloads.jobs)..ignore();
    final plan = await showDialog<DownloadFill>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => _FillDialog(inspection: inspection),
    );
    if (plan == null || !mounted) return;
    await updater.fill(plan);
    if (!mounted) return;
    final message = updater.error ?? updater.status;
    if (message.trim().isNotEmpty) showMessage(context, message);
    await widget.downloads.refresh();
  }

  bool _downloadOperationCurrent(int epoch) =>
      mounted && widget.store.profileEpoch == epoch && widget.store.canDownload;

  void _closeProgressDialog(
    NavigatorState navigator,
    DialogRoute<void>? dialog,
  ) {
    if (navigator.mounted && dialog != null && dialog.isActive) {
      navigator.removeRoute(dialog);
    }
  }

  Future<void> _remove(DownloadedDrama item, Set<String> ids) async {
    if (_busy || ids.isEmpty || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    setState(() => _busy = true);
    try {
      final confirmed = await confirmRemoval(
        context,
        title: tr('删除 {0} 集？', [ids.length]),
        message: tr('视频文件会一起删除。'),
        action: tr('删除'),
      );
      if (!confirmed || !_downloadOperationCurrent(epoch) || !mounted) return;
      final removed = await removeDownloads(
        context,
        ids.toList(),
        done: tr('已删除'),
        isCurrent: () => _downloadOperationCurrent(epoch),
      );
      if (!_downloadOperationCurrent(epoch)) return;
      await widget.downloads.refresh();
      if (!_downloadOperationCurrent(epoch) || !mounted) return;
      if (removed &&
          ids.length == item.episodes.length &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      } else {
        setState(() => _selection = null);
      }
    } catch (error) {
      if (_downloadOperationCurrent(epoch) && mounted) {
        showMessage(context, '$error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _merge(DownloadedDrama item, Set<String> ids) async {
    if (_busy || ids.isEmpty || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    setState(() => _busy = true);
    try {
      final queued = await enqueueMerges(context, widget.merges, [
        [
          for (final job in item.episodes)
            if (ids.contains(job.id)) job,
        ],
      ], isCurrent: () => _downloadOperationCurrent(epoch));
      if (_downloadOperationCurrent(epoch) && queued) {
        setState(() => _selection = null);
      }
    } catch (error) {
      if (_downloadOperationCurrent(epoch) && mounted) {
        showMessage(context, '$error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(DownloadedDrama item, Set<String> ids) async {
    if (_busy || ids.isEmpty || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    final jobs = [
      for (final job in item.episodes)
        if (ids.contains(job.id)) job,
    ];
    final exported = ValueNotifier(0);
    DialogRoute<void>? dialog;
    setState(() => _busy = true);
    try {
      final granted = await AppDevice.requestVideoExport();
      if (!_downloadOperationCurrent(epoch) || !mounted) return;
      if (!granted) throw AppFailure(tr('未获得存储权限，无法导出'));
      final delete = widget.store.deleteAfterManualExport;
      dialog = DialogRoute<void>(
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        barrierColor:
            DialogTheme.of(context).barrierColor ??
            Theme.of(context).dialogTheme.barrierColor ??
            Colors.black54,
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        barrierDismissible: false,
        animationStyle: cineDialogAnimation(context),
        builder: (context) => _downloadProgressDialog(
          context,
          title: tr('导出到 Movies'),
          count: exported,
          total: jobs.length,
          label: (count) => tr('已导出 {0} / {1} 集', [count, jobs.length]),
        ),
      );
      unawaited(navigator.push(dialog));
      final failures = <String>[];
      for (final job in jobs) {
        if (!_downloadOperationCurrent(epoch)) break;
        try {
          await exportDownload(repository, job, delete: delete);
          exported.value++;
        } catch (error) {
          failures.add('$error');
        }
      }
      _closeProgressDialog(navigator, dialog);
      await widget.downloads.refresh();
      if (!_downloadOperationCurrent(epoch) || !mounted) return;
      showMessage(
        context,
        failures.isEmpty
            ? tr('已导出到 Movies/{0}', [safeFileName(item.drama.title)])
            : tr('{0} 集未能导出：{1}', [failures.length, failures.first]),
      );
      if (delete &&
          exported.value == item.episodes.length &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      } else {
        setState(() => _selection = null);
      }
    } catch (error) {
      if (_downloadOperationCurrent(epoch) && mounted) {
        showMessage(context, '$error');
      }
    } finally {
      _closeProgressDialog(navigator, dialog);
      exported.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _generatePreviews(DownloadedDrama item, Set<String> ids) async {
    if (_busy || _playing || ids.isEmpty) return;
    final scope = AppScope.of(context);
    if (scope.backgroundPlayback?.active == true) {
      showMessage(context, tr('请先关闭后台播放器，再生成预览图'));
      return;
    }
    final store = widget.store;
    bool allowed() =>
        store.canDownload &&
        store.allowsPlaybackSource(item.drama.source) &&
        !store.isIncognito(item.drama.source);
    if (!allowed()) {
      showMessage(context, tr('当前用户或无痕模式不支持生成预览图'));
      return;
    }
    final jobs = item.episodes.where((job) => ids.contains(job.id)).toList();
    if (jobs.isEmpty) return;
    final epoch = store.profileEpoch;
    final generator = LocalPreviewGenerator(scope.repository, store.profile.id);
    _previewGenerator = generator;
    void checkAccess() {
      if (epoch != store.profileEpoch ||
          !allowed() ||
          scope.backgroundPlayback?.active == true) {
        generator.cancel();
      }
    }

    store.sessionListenable.addListener(checkAccess);
    store.sourceListenable.addListener(checkAccess);
    scope.backgroundPlayback?.addListener(checkAccess);
    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = ValueNotifier(0);
    setState(() => _busy = true);
    final dialog = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => _downloadProgressDialog(
        context,
        title: tr('生成进度条预览图'),
        count: progress,
        total: jobs.length,
        label: (count) => tr('已处理 {0} / {1} 集', [count, jobs.length]),
        actions: [
          CineFilterPill(
            onPressed: generator.cancel,
            label: tr('停止'),
            icon: Icons.stop_rounded,
          ),
        ],
      ),
    );
    var succeeded = 0;
    try {
      unawaited(navigator.push(dialog));
      for (final job in jobs) {
        if (generator.cancelled) break;
        try {
          if (await generator.generate(job)) succeeded++;
        } catch (_) {
          if (generator.cancelled) break;
        }
        progress.value++;
      }
      await generator.trimCache().catchError((Object _) {});
    } finally {
      store.sessionListenable.removeListener(checkAccess);
      store.sourceListenable.removeListener(checkAccess);
      scope.backgroundPlayback?.removeListener(checkAccess);
      _previewGenerator = null;
      if (navigator.mounted && dialog.isActive) navigator.removeRoute(dialog);
      progress.dispose();
      if (mounted) {
        setState(() => _busy = false);
        if (epoch == store.profileEpoch && allowed()) {
          showMessage(
            context,
            generator.cancelled
                ? tr('已停止，{0} 集预览图可用', [succeeded])
                : tr('{0} 集预览图可用，{1} 集未生成', [
                    succeeded,
                    jobs.length - succeeded,
                  ]),
          );
        }
      }
    }
  }

  Future<void> _cacheSelectedDanmaku(
    DownloadedDrama item,
    Set<String> ids,
  ) async {
    final jobs = [
      for (final job in item.episodes)
        if (ids.contains(job.id)) job,
    ];
    if (jobs.isEmpty) return;
    await _cacheDanmakuJobs(item, jobs);
  }

  Future<int> _resolveJobDurationMs(
    AppRepository repository,
    MediaExecutor executor,
    DownloadJob job,
  ) async {
    if (job.durationMs > 0) return job.durationMs;
    final plan = await repository.localPlayback(job.drama, job.episode);
    if (plan == null || !plan.local) {
      throw AppFailure(tr('第 {0} 集本地文件不可用', [job.episode.number]));
    }
    try {
      final probe = await executor.probe(plan.url);
      if (probe.duration.isFinite && probe.duration > 0) {
        return (probe.duration * 1000).round();
      }
      throw AppFailure(tr('无法读取第 {0} 集时长', [job.episode.number]));
    } finally {
      if (plan.session.isNotEmpty) {
        unawaited(repository.release(plan.session));
      }
    }
  }

  Future<void> _cacheDanmakuJobs(
    DownloadedDrama item,
    List<DownloadJob> jobs,
  ) async {
    if (_busy || jobs.isEmpty || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    final executor = FFmpegExecutor();
    final progress = ValueNotifier(0);
    final stopping = ValueNotifier(false);
    var stopped = false;
    DialogRoute<void>? dialog;
    setState(() => _busy = true);
    try {
      dialog = DialogRoute<void>(
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        barrierColor:
            DialogTheme.of(context).barrierColor ??
            Theme.of(context).dialogTheme.barrierColor ??
            Colors.black54,
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        barrierDismissible: false,
        animationStyle: cineDialogAnimation(context),
        builder: (context) => _downloadProgressDialog(
          context,
          title: tr('缓存弹幕'),
          count: progress,
          total: jobs.length,
          label: (count) => tr('已处理 {0} / {1} 集', [count, jobs.length]),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: stopping,
              builder: (context, isStopping, _) {
                final label = isStopping ? tr('正在停止…') : tr('停止');
                final stop = isStopping
                    ? null
                    : () {
                        stopped = true;
                        stopping.value = true;
                      };
                return CineFilterPill(
                  label: label,
                  icon: Icons.stop_rounded,
                  onPressed: stop,
                );
              },
            ),
          ],
        ),
      );
      unawaited(navigator.push(dialog));
      var succeeded = 0;
      var totalItems = 0;
      final failures = <String>[];
      for (final job in jobs) {
        if (stopped || !_downloadOperationCurrent(epoch)) break;
        try {
          final durationMs = await _resolveJobDurationMs(
            repository,
            executor,
            job,
          );
          if (stopped || !_downloadOperationCurrent(epoch)) break;
          totalItems += await repository.cacheDownloadDanmaku(
            job.id,
            durationMs: durationMs,
          );
          succeeded++;
        } catch (error) {
          failures.add('$error');
        }
        progress.value++;
      }
      _closeProgressDialog(navigator, dialog);
      await widget.downloads.refresh();
      if (!_downloadOperationCurrent(epoch) || !mounted) return;
      final summary = stopped
          ? tr('已停止，已缓存 {0} 集弹幕（共 {1} 条）', [succeeded, totalItems])
          : failures.isEmpty
          ? tr('已缓存 {0} 集弹幕，共 {1} 条', [succeeded, totalItems])
          : tr('已缓存 {0} 集，{1} 集失败：{2}', [
              succeeded,
              failures.length,
              failures.first,
            ]);
      showMessage(context, summary);
      setState(() => _selection = null);
    } catch (error) {
      if (_downloadOperationCurrent(epoch) && mounted) {
        showMessage(context, '$error');
      }
    } finally {
      _closeProgressDialog(navigator, dialog);
      progress.dispose();
      stopping.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(DownloadedDrama item, int index) async {
    if (_playing || _busy || !widget.store.canDownload) return;
    _playing = true;
    try {
      final episode = item.episodes[index].episode;
      final watch = widget.store.watched(item.drama.id);
      final position = watch?.episode == episode.number && !watch!.finished
          ? watch.position
          : 0.0;
      final background = AppScope.of(context).backgroundPlayback;
      final docked = background?.takeMatching(
        item.drama.id,
        episodeCount: item.episodes.length,
        index: index,
        episodeNumber: episode.number,
      );
      final PlaybackHandle handle;
      if (docked != null) {
        handle = docked;
        if (index != handle.session.index) {
          handle.session.start(index, position: position);
        } else if (handle.session.paused) {
          handle.session.setPlaying(true);
        }
      } else {
        background?.stop();
        handle = PlaybackHandle(
          repository: AppScope.of(context).repository,
          store: widget.store,
          detail: DramaDetail(item.drama, [
            for (final job in item.episodes) job.episode,
          ]),
          index: index,
          position: position,
          preopen: widget.store.playbackPreferences.preopens(
            television: AppScope.of(context).television,
          ),
          television: AppScope.of(context).television,
        );
        handle.session.start(index, position: position);
      }
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaybackPage(store: widget.store, handle: handle),
        ),
      );
    } finally {
      _playing = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.sessionListenable,
      widget.store.historyListenable,
      widget.store.preferencesListenable,
      widget.downloads,
      _updater,
    ]),
    builder: (context, _) {
      final item = downloadedDramas(
        widget.downloads.jobs,
      ).where((entry) => entry.drama.id == widget.drama.id).firstOrNull;
      final selection = item == null
          ? null
          : _selection?.intersection({for (final job in item.episodes) job.id});
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: _offlineDrama(context, item, selection),
      );
    },
  );

  void _openDetail(Drama drama) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama),
  );

  Widget _offlineDrama(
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
      maxContentWidth: AppLayoutWidth.wideContent,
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
            onPressed: item == null || _busy ? null : () => _setSelection({}),
          ),
        ] else ...[
          CineRoundAction(
            icon: all ? Icons.deselect_rounded : Icons.select_all_rounded,
            label: all ? tr('取消全选') : tr('全选'),
            selected: all,
            onPressed: _busy || ids.isEmpty
                ? null
                : () => _setSelection(all ? {} : ids),
          ),
          CineRoundAction(
            icon: Icons.done_rounded,
            label: tr('完成'),
            onPressed: () => _setSelection(null),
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
                if (Platform.isAndroid)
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
      footer: ShellMetrics.maybeOf(context) == null
          ? DockedPlaybackBar(store: widget.store, bottomInset: true)
          : null,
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
                          style: AppDesign.of(context).meta.copyWith(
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
          topPadding: top,
          bottomPadding: bottom,
          touch: isTouchPlatform(context),
          onSelect: _setSelection,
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
    final design = AppDesign.of(context);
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
            child: CinePosterFrame(
              borderRadius: BorderRadius.circular(10),
              child: DramaCover(
                drama: item.drama,
                radius: 0,
                details: false,
                adaptiveDecode: true,
              ),
            ),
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

class _OfflineEpisodeCard extends StatelessWidget {
  const _OfflineEpisodeCard({
    super.key,
    required this.job,
    required this.watching,
    required this.selected,
    required this.onTap,
    required this.onSelect,
    required this.touch,
  });
  final DownloadJob job;
  final bool watching;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback onSelect;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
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
      onLongPress: touch ? onSelect : null,
      child: CinePressable(
        expand: true,
        checked: selected,
        haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
        semanticLabel: [title, if (episode.vip) 'VIP', ...meta].join(tr('，')),
        borderRadius: BorderRadius.circular(CineRadius.radiusMD),
        onTap: onTap,
        onLongPress: !touch && selected == null ? onSelect : null,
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

const _cardHeight = 72.0;
const _cardGap = 12.0;
const _gridTop = 12.0;

class _EpisodeList extends StatefulWidget {
  const _EpisodeList({
    required this.header,
    required this.episodes,
    required this.watched,
    required this.selection,
    required this.inset,
    required this.touch,
    required this.onSelect,
    required this.onPlay,
    required this.topPadding,
    required this.bottomPadding,
  });
  final List<Widget> header;
  final List<DownloadJob> episodes;
  final int? watched;
  final Set<String>? selection;
  final double inset;
  final bool touch;
  final ValueChanged<Set<String>> onSelect;
  final ValueChanged<int> onPlay;
  final double topPadding;
  final double bottomPadding;

  @override
  State<_EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends State<_EpisodeList> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  int? _dragPointer;
  bool _marked = false;
  bool _swallowTap = false;
  int _dragAnchor = 0;
  Set<String> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _width = 0;
  double _height = 0;
  int _columns = 1;
  double _itemHeight = _cardHeight;

  double get _itemExtent => _itemHeight + _cardGap;

  List<DownloadJob> get _episodes => widget.episodes;

  @override
  void didUpdateWidget(_EpisodeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection == null ||
        widget.touch != oldWidget.touch ||
        _episodes.length != oldWidget.episodes.length ||
        _episodes.indexed.any(
          (entry) => entry.$2.id != oldWidget.episodes[entry.$1].id,
        )) {
      _dragEnd();
    }
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top => (_headerKey.currentContext?.size?.height ?? 0) + _gridTop;

  double get _cardWidth =>
      (_width - widget.inset * 2 - _cardGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cardWidth + _cardGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cardWidth ||
            y % _itemExtent > _itemHeight)) {
      return null;
    }
    final rows = (_episodes.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _itemExtent).floor().clamp(0, rows - 1);
    final index = row * _columns + column;
    if (index < _episodes.length) return index;
    return exact ? null : _episodes.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null || _dragAnchor >= _episodes.length) return;
    _marked = true;
    final range = {
      for (
        var item = min(index, _dragAnchor);
        item <= max(index, _dragAnchor);
        item++
      )
        _episodes[item].id,
    };
    widget.onSelect(
      adds ? _dragBase.union(range) : _dragBase.difference(range),
    );
  }

  void _toggle(int index) {
    if (_swallowTap || _marked || index >= _episodes.length) return;
    final selection = {...?widget.selection};
    final id = _episodes[index].id;
    if (!selection.remove(id)) selection.add(id);
    widget.onSelect(selection);
  }

  void _dragStart(Offset point) {
    final selection = widget.selection;
    final index = _hit(point, exact: true);
    if (selection == null || index == null) return;
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    if (widget.touch) _mark(index);
  }

  void _longPressStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    unawaited(HapticFeedback.selectionClick());
    final selection = widget.selection ?? const <String>{};
    _dragAdds = !selection.contains(_episodes[index].id);
    _dragAnchor = index;
    _dragBase = Set.of(selection);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null && (_marked || index != _dragAnchor)) _mark(index);
    if (_marked && _edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _pointerUp() {
    _swallowTap = _marked;
    scheduleMicrotask(() => _swallowTap = false);
    _dragEnd();
  }

  void _dragEnd() {
    _dragPointer = null;
    _dragAdds = null;
    _dragPoint = null;
    _marked = false;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final topEdge = widget.topPadding + zone;
    final bottomEdge = _height - widget.bottomPadding - zone;
    if (topEdge >= bottomEdge) return 0;
    final depth = y < topEdge
        ? y - topEdge
        : y > bottomEdge
        ? y - bottomEdge
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _width = constraints.maxWidth;
      _height = constraints.maxHeight;
      final fontSize = AppDesign.of(context).cardTitle.fontSize!;
      final scaledText =
          MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
      _itemHeight = (_cardHeight * max(1.0, scaledText)).ceilToDouble();
      final minimum = isCompactUi(context) ? 160.0 : 220.0;
      _columns = max(
        1,
        ((_width - widget.inset * 2 + _cardGap) / (minimum + _cardGap)).floor(),
      );
      final selection = widget.selection;
      final selecting = selection != null;
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(
            child: KeyedSubtree(
              key: _headerKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.header,
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _gridTop,
              widget.inset,
              widget.bottomPadding,
            ),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _columns,
                crossAxisSpacing: _cardGap,
                mainAxisSpacing: _cardGap,
                mainAxisExtent: _itemHeight,
              ),
              itemCount: _episodes.length,
              itemBuilder: (context, index) {
                final job = _episodes[index];
                return _OfflineEpisodeCard(
                  key: ValueKey(job.id),
                  job: job,
                  watching: !selecting && job.episode.number == widget.watched,
                  selected: selection?.contains(job.id),
                  touch: widget.touch,
                  onTap: selecting
                      ? () => _toggle(index)
                      : () => widget.onPlay(index),
                  onSelect: () => _toggle(index),
                );
              },
            ),
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          onLongPressStart: (details) => _longPressStart(details.localPosition),
          onLongPressMoveUpdate: (details) => _dragMove(details.localPosition),
          onLongPressEnd: (_) => _dragEnd(),
          onLongPressCancel: _dragEnd,
          child: list,
        );
      }
      return Listener(
        onPointerDown: (event) {
          if (!selecting ||
              _dragPointer != null ||
              event.kind != PointerDeviceKind.mouse ||
              event.buttons != kPrimaryMouseButton ||
              event.localPosition.dx >= _width - 12) {
            return;
          }
          _dragStart(event.localPosition);
          if (_dragAdds != null) _dragPointer = event.pointer;
        },
        onPointerMove: (event) {
          if (event.pointer != _dragPointer) return;
          if (event.buttons != kPrimaryMouseButton) return _dragEnd();
          _dragMove(event.localPosition);
        },
        onPointerUp: (event) {
          if (event.pointer == _dragPointer) _pointerUp();
        },
        onPointerCancel: (event) {
          if (event.pointer == _dragPointer) _dragEnd();
        },
        child: list,
      );
    },
  );
}

class _FillDialog extends StatelessWidget {
  const _FillDialog({required this.inspection});
  final Future<DownloadFill> inspection;

  Widget _button(
    BuildContext context,
    String label, {
    DownloadFill? result,
    bool primary = false,
  }) {
    void close() => Navigator.pop(context, result);
    return primary
        ? CineActionPill(label: label, onPressed: close)
        : CineFilterPill(autofocus: true, label: label, onPressed: close);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DownloadFill>(
    future: inspection,
    builder: (context, snapshot) {
      final plan = snapshot.data;
      final Widget content;
      final List<Widget> actions;
      if (snapshot.hasError) {
        content = Text('${snapshot.error}');
        actions = [_button(context, tr('关闭'))];
      } else if (plan == null) {
        content = Row(
          spacing: 16,
          children: [
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            Flexible(child: Text(tr('正在读取最新分集…'))),
          ],
        );
        actions = [_button(context, tr('取消'))];
      } else {
        final vip = plan.skippedVip > 0
            ? tr('\n另有 {0} 集 VIP，下载设置里没有包含 VIP 集，不会加入。', [plan.skippedVip])
            : '';
        content = Text(
          plan.missing == 0
              ? tr('本剧已全部下载，没有需要补齐的集。{0}', [vip])
              : tr('本剧还有 {0} 集没有下载，确认后加入下载。{1}', [plan.missing, vip]),
        );
        actions = plan.missing == 0
            ? [_button(context, tr('知道了'))]
            : [
                _button(context, tr('取消')),
                _button(
                  context,
                  tr('补齐 {0} 集', [plan.missing]),
                  result: plan,
                  primary: true,
                ),
              ];
      }
      final state = snapshot.hasError ? 2 : (plan == null ? 0 : 1);
      final title = tr('补齐缺集');
      final body = AnimatedSize(
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
        alignment: Alignment.topLeft,
        child: FadeSwitcher(
          duration: Motion.short,
          alignment: AlignmentDirectional.topStart,
          child: KeyedSubtree(key: ValueKey(state), child: content),
        ),
      );
      return CineDialogPanel(title: title, body: body, actions: actions);
    },
  );
}

Widget _downloadProgressDialog(
  BuildContext context, {
  required String title,
  required ValueListenable<int> count,
  required int total,
  required String Function(int count) label,
  List<Widget> actions = const [],
}) {
  final body = ValueListenableBuilder<int>(
    valueListenable: count,
    builder: (context, value, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Text(label(value), style: tabular(AppDesign.of(context).body)),
        LinearProgressIndicator(value: value / total),
      ],
    ),
  );
  return PopScope(
    canPop: false,
    child: CineDialogPanel(title: title, body: body, actions: actions),
  );
}
