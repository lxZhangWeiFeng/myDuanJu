import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_library_poster.dart';
import '../components/cine_poster_card.dart';
import '../components/cine_pressable.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/player_status.dart' show formatNetworkSpeed;
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/copy_feedback.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 3, vsync: this)
    ..addListener(_tabChanged);
  final _sources = ['', '', ''];
  Set<String>? _selection;
  bool _busy = false;

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _mergeTab => _tabs.index == 2;

  @override
  void initState() {
    super.initState();
    widget.downloads.watch();
  }

  @override
  void didUpdateWidget(DownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads.unwatch();
      widget.downloads.watch();
    }
  }

  @override
  void dispose() {
    widget.downloads.unwatch();
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _setSelection(Set<String>? ids) => setState(() => _selection = ids);
  void _setSource(int index, String source) =>
      setState(() => _sources[index] = source);

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  bool _downloadOperationCurrent(int epoch) =>
      mounted && widget.store.profileEpoch == epoch && widget.store.canDownload;
  Future<void> _run(
    Future<void> Function() action, {
    Future<bool> Function()? confirm,
  }) async {
    if (_busy) return;
    final downloads = widget.downloads;
    final epoch = widget.store.profileEpoch;
    setState(() => _busy = true);
    String? failure;
    try {
      if (confirm != null &&
          (!await confirm() || !_downloadOperationCurrent(epoch))) {
        return;
      }
      try {
        await action();
      } catch (error) {
        failure = '$error';
      }
      try {
        await downloads.refresh();
        failure ??= downloads.error;
      } catch (error) {
        failure ??= '$error';
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }

    if (failure != null &&
        mounted &&
        epoch == widget.store.profileEpoch &&
        identical(downloads, widget.downloads)) {
      showMessage(context, failure);
    }
  }

  void _control(DownloadJob job) => _run(
    () => AppScope.of(
      context,
    ).repository.controlDownloads(job.active ? 'pause' : 'resume', id: job.id),
  );

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        tr('{0} 集未能处理：{1}', [
          result.failures.length,
          result.failures.values.first,
        ]),
      );
    }
  });

  Future<void> _cancelMerge(MergeTask task) async {
    if (_busy || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    setState(() => _busy = true);
    try {
      if (task.state == MergeState.running &&
          !await confirmRemoval(
            context,
            title: tr('取消正在运行的合并任务？'),
            message: tr('当前合并进度将丢失，原下载文件会保留。'),
            action: tr('取消合并'),
          )) {
        return;
      }
      if (_downloadOperationCurrent(epoch)) widget.merges.cancel(task);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel(Set<String> ids) => _removeJobs(
    ids.toList(),
    title: tr('取消下载 {0} 集？', [ids.length]),
    message: tr('已下载的部分会一起删除。'),
    action: tr('取消下载'),
    done: tr('已取消下载'),
  );

  Future<void> _removeJobs(
    List<String> ids, {
    required String title,
    required String message,
    required String action,
    required String done,
  }) async {
    if (_busy || ids.isEmpty || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    await _run(
      () async {
        final removed = await removeDownloads(
          context,
          ids,
          done: done,
          isCurrent: () => _downloadOperationCurrent(epoch),
        );
        if (removed && _downloadOperationCurrent(epoch)) {
          setState(() => _selection = null);
        }
      },
      confirm: () => confirmRemoval(
        context,
        title: title,
        message: message,
        action: action,
      ),
    );
  }

  _View _viewFor(
    int index,
    List<DownloadJob> jobs,
    List<DownloadedDrama> archive,
  ) {
    final sources = switch (index) {
      0 => downloadSources(jobs),
      1 => downloadSources(archive.map((item) => item.episodes.first)),
      _ => const <SourceSite>[],
    };
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = index == 0
        ? jobs.where((job) => shown(job.drama)).toList()
        : const <DownloadJob>[];
    final downloaded = index == 1
        ? archive.where((item) => shown(item.drama)).toList()
        : const <DownloadedDrama>[];
    return (
      pending: pending,
      downloaded: downloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in pending) job.id}
                  : {for (final item in downloaded) item.drama.id},
            ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
    ]),
    builder: (context, _) => _guardEdit(_collection(context)),
  );

  Widget _collection(BuildContext context) {
    final index = _tabs.index;
    final jobs = widget.downloads.jobs;
    final pendingJobs = pendingDownloads(jobs);
    final archivedDramas = downloadedDramas(jobs);
    final views = [
      for (var page = 0; page < _tabs.length; page++)
        _viewFor(page, pendingJobs, archivedDramas),
    ];
    final view = views[index];
    final available = widget.downloads.available;
    final selection = view.selection;
    final selected = selection?.isNotEmpty == true && !_busy;
    final pending = pendingJobs.length;
    final archived = archivedDramas.length;
    final merging = widget.merges.active;
    final visibleIds = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final all =
        selection != null &&
        visibleIds.isNotEmpty &&
        selection.length == visibleIds.length;
    return CinePageFrame(
      title: tr('下载中心'),
      back: true,
      scrollKey: index,
      actions: [
        if (selection != null)
          CineRoundAction(
            icon: Icons.done_rounded,
            label: tr('完成'),
            onPressed: () => _setSelection(null),
          )
        else if (available && !_mergeTab)
          CineRoundAction(
            icon: Icons.check_box_outlined,
            label: tr('编辑'),
            onPressed: !_busy && _editable(view)
                ? () => _setSelection({})
                : null,
          ),
      ],
      ribbon: !available || selection != null
          ? null
          : CineSegmentedControl<int>(
              semanticLabel: tr('下载'),
              value: index,
              onChanged: (page) => _tabs.animateTo(
                page,
                duration: Motion.of(context, Motion.medium),
              ),
              segments: [
                CineSegment(
                  value: 0,
                  label: pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending]),
                ),
                CineSegment(
                  value: 1,
                  label: archived == 0 ? tr('已下载') : tr('已下载 {0}', [archived]),
                ),
                CineSegment(
                  value: 2,
                  label: merging == 0 ? tr('合并') : tr('合并 {0}', [merging]),
                ),
              ],
            ),
      batch: !available || selection == null
          ? null
          : CineBatchBar(
              label: _selectedTitle(selection),
              actions: [
                CineFilterPill(
                  label: all ? tr('取消全选') : tr('全选'),
                  onPressed: visibleIds.isEmpty || _busy
                      ? null
                      : () => _setSelection(all ? {} : visibleIds),
                ),
                if (_downloadedTab) ...[
                  CineFilterPill(
                    icon: Icons.merge_rounded,
                    label: selection.isEmpty
                        ? tr('合并')
                        : tr('各自合并 {0} 部', [selection.length]),
                    onPressed: selected ? () => _mergeSelected(view) : null,
                  ),
                  CineActionPill(
                    label: tr('删除'),
                    icon: Icons.delete_outline_rounded,
                    danger: true,
                    onPressed: selected ? () => _removeSelected(view) : null,
                  ),
                ] else
                  CineActionPill(
                    icon: Icons.close_rounded,
                    label: tr('取消下载'),
                    danger: true,
                    onPressed: selected ? () => _cancel(selection) : null,
                  ),
              ],
            ),
      body: (context, top, bottom, inset) => !available
          ? CineCollectionScroll(
              top: top,
              bottom: bottom,
              slivers: [
                SliverToBoxAdapter(
                  child: CineEmptyState(
                    title: tr('当前用户没有下载权限'),
                    description: '',
                    icon: Icons.lock_outline_rounded,
                  ),
                ),
              ],
            )
          : CineTabViewport(
              controller: _tabs,
              active: index,
              swipe: selection == null,
              page: (page) => LayoutBuilder(
                builder: (context, constraints) {
                  final model = views[page];
                  final pageInset = page == 1
                      ? inset
                      : math.max(
                          inset,
                          (constraints.maxWidth - AppLayoutWidth.settings) / 2,
                        );
                  return CineCollectionScroll(
                    key: PageStorageKey(('downloads', page)),
                    primary: false,
                    top: top,
                    bottom: bottom,
                    slivers: [
                      if (widget.downloads.networkBlocked)
                        _downloadBlock(
                          pageInset,
                          CineNotice(
                            icon: Icons.wifi_off_rounded,
                            message: tr('当前为移动网络，已按仅 Wi-Fi 设置暂停下载'),
                            warning: true,
                          ),
                        ),
                      if (page != 2) ...[
                        if (_downloadError(context) case final error?)
                          _downloadBlock(pageInset, error),
                        if (_missingDownloads() case final action?)
                          _downloadBlock(pageInset, action),
                      ],
                      if (model.sources.length >= 2)
                        _downloadBlock(
                          pageInset,
                          CineSourcePills(
                            sources: model.sources,
                            selected: model.source,
                            onSelect: (id) => _setSource(page, id),
                          ),
                        ),
                      switch (page) {
                        0 => _collectionPending(model, pageInset),
                        1 => _collectionArchive(model, pageInset),
                        _ => _collectionMerge(pageInset),
                      },
                    ],
                  );
                },
              ),
            ),
    );
  }

  Widget _downloadBlock(double inset, Widget child) => SliverToBoxAdapter(
    child: Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
      child: child,
    ),
  );

  Widget _collectionPending(_View view, double inset) {
    final pending = view.pending;
    if (pending.isEmpty) {
      return _downloadBlock(
        inset,
        CineEmptyState(
          title: tr('没有正在下载的剧集'),
          description: '',
          icon: Icons.download_rounded,
        ),
      );
    }
    final counts = <String, int>{};
    for (final job in pending) {
      counts.update(job.state, (count) => count + 1, ifAbsent: () => 1);
    }
    final active = pending.where((job) => job.active).toList();
    final resumable = pending.where((job) => job.resumable).toList();
    final failed = pending.where((job) => job.state == 'failed').toList();
    final indices = {for (final (index, job) in pending.indexed) job.id: index};
    return SliverMainAxisGroup(
      slivers: [
        _downloadBlock(
          inset,
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (state, label, icon) in [
                ('downloading', tr('下载中'), Icons.download_rounded),
                ('converting', tr('处理中'), Icons.autorenew_rounded),
                ('queued', tr('等待'), Icons.schedule_rounded),
                ('paused', tr('已暂停'), Icons.pause_rounded),
                ('failed', tr('失败'), Icons.error_outline_rounded),
              ])
                if (counts[state] case final count?)
                  CineBadge(
                    label: '$label $count',
                    icon: icon,
                    tone: state == 'downloading'
                        ? CineBadgeTone.accent
                        : CineBadgeTone.neutral,
                  ),
            ],
          ),
        ),
        if (view.selection == null)
          _downloadBlock(
            inset,
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                CineFilterPill(
                  label: tr('全部暂停'),
                  icon: Icons.pause_rounded,
                  onPressed: active.isEmpty || _busy
                      ? null
                      : () => _controlAll('pause', active),
                ),
                CineFilterPill(
                  label: tr('全部继续'),
                  icon: Icons.play_arrow_rounded,
                  onPressed: resumable.isEmpty || _busy
                      ? null
                      : () => _controlAll('resume', resumable),
                ),
                if (failed.isNotEmpty)
                  CineFilterPill(
                    label: tr('仅重试失败'),
                    icon: Icons.refresh_rounded,
                    onPressed: _busy
                        ? null
                        : () => _controlAll('resume', failed),
                  ),
              ],
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverList.separated(
            itemCount: pending.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            findItemIndexCallback: (key) =>
                indices[(key as ValueKey<String>).value],
            itemBuilder: (_, index) {
              final job = pending[index];
              final selection = view.selection;
              return _CineDownloadJobCard(
                key: ValueKey(job.id),
                job: job,
                conversion: widget.converter.progressOf(job.id),
                selected: selection?.contains(job.id),
                onTap: selection == null
                    ? () => _openJob(job)
                    : () => _toggle(job.id),
                onSelect: selection == null
                    ? () => _setSelection({job.id})
                    : null,
                onControl: selection != null || _busy
                    ? null
                    : () => _control(job),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _collectionArchive(_View view, double inset) {
    if (view.downloaded.isEmpty) {
      return _downloadBlock(
        inset,
        CineEmptyState(
          title: tr('没有下载完成的剧集'),
          description: '',
          icon: Icons.download_done_rounded,
        ),
      );
    }
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent - inset * 2;
        final grid = CineLibraryPoster.gridDelegate(context, width);
        return SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverGrid.builder(
            gridDelegate: grid,
            itemCount: view.downloaded.length,
            itemBuilder: (context, index) {
              final item = view.downloaded[index];
              final id = item.drama.id;
              final selection = view.selection;
              return Focus(
                key: ValueKey(id),
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => wrapGridRow(
                  index,
                  grid.crossAxisCount,
                  view.downloaded.length,
                  event,
                ),
                child: CineLibraryPoster(
                  drama: item.drama,
                  caption: tr('{0} 集 · {1}', [
                    item.episodes.length,
                    formatBytes(item.bytes),
                  ]),
                  meta: SourceSite.byId(item.drama.source).name,
                  badge: item.pending > 0
                      ? tr('{0} 集下载中', [item.pending])
                      : null,
                  badgeTone: CineBadgeTone.accent,
                  selected: selection?.contains(id),
                  onLongPress: selection == null
                      ? () => _setSelection({id})
                      : null,
                  onTap: selection != null
                      ? () => _toggle(id)
                      : () => openPage<void>(
                          context,
                          (_) => DownloadedDramaPage(
                            store: widget.store,
                            downloads: widget.downloads,
                            merges: widget.merges,
                            drama: item.drama,
                          ),
                        ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _collectionMerge(double inset) {
    final tasks = widget.merges.tasks.reversed.toList();
    if (tasks.isEmpty) {
      return _downloadBlock(
        inset,
        CineEmptyState(
          title: tr('没有合并任务'),
          description: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
          icon: Icons.merge_rounded,
        ),
      );
    }
    return SliverMainAxisGroup(
      slivers: [
        _downloadBlock(
          inset,
          CineSectionHeader(
            title: tr('合并'),
            count: tasks.length,
            actionLabel: tr('清除已结束'),
            actionIcon: Icons.clear_all_rounded,
            onAction: tasks.any((task) => task.finished)
                ? widget.merges.clearFinished
                : null,
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverList.separated(
            itemCount: tasks.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, index) {
              final task = tasks[index];
              final progress = task.progress;
              final state = switch (task.state) {
                MergeState.queued => tr('等待合并'),
                MergeState.running when progress != null =>
                  '${task.status} ${(progress * 100).floor()}%',
                MergeState.running => task.status,
                MergeState.done => tr('已完成'),
                MergeState.failed => tr('失败'),
                MergeState.cancelled => tr('已取消'),
              };
              final detail = switch (task.state) {
                MergeState.running => switch (task.remaining) {
                  final remaining? => _remainingLabel(remaining),
                  null => '',
                },
                MergeState.queued => tr('{0} 集', [task.jobs.length]),
                _ => task.message,
              };
              return _CineTransferCard(
                key: ValueKey(task.id),
                drama: task.drama,
                title: task.fileName,
                state: state,
                detail: detail,
                failed: task.state == MergeState.failed,
                active: task.state == MergeState.running,
                progress: task.state == MergeState.done ? 1 : progress,
                action: task.finished
                    ? null
                    : CineRoundAction(
                        icon: Icons.close_rounded,
                        label: tr('取消合并'),
                        onPressed: _busy ? null : () => _cancelMerge(task),
                      ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _collectionJobError(DownloadJob job) => unawaited(
    showDialog<void>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => CineDialogPanel(
        title: tr('第 {0} 集下载失败', [job.episode.number]),
        body: SelectableText(job.error, style: AppDesign.of(context).body),
        actions: [
          CineFilterPill(
            label: tr('复制'),
            icon: Icons.copy_rounded,
            onPressed: () =>
                unawaited(copyWithFeedback(context, job.error, tr('已复制错误信息'))),
          ),
          CineFilterPill(
            label: tr('关闭'),
            onPressed: () => Navigator.pop(context),
          ),
          CineActionPill(
            label: tr('重试'),
            icon: Icons.refresh_rounded,
            onPressed: _busy
                ? null
                : () {
                    Navigator.pop(context);
                    _control(job);
                  },
          ),
        ],
      ),
    ),
  );

  Widget _guardEdit(Widget child) => PopScope(
    canPop: _selection == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _setSelection(null);
    },
    child: child,
  );

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Future<void> _mergeSelected(_View view) async {
    if (_busy || !widget.store.canDownload) return;
    final epoch = widget.store.profileEpoch;
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    if (groups.isEmpty) return;
    setState(() => _busy = true);
    try {
      final queued = await enqueueMerges(
        context,
        widget.merges,
        groups,
        isCurrent: () => _downloadOperationCurrent(epoch),
      );
      if (queued && _downloadOperationCurrent(epoch)) {
        setState(() => _selection = null);
      }
    } catch (error) {
      if (mounted && _downloadOperationCurrent(epoch)) {
        showMessage(context, '$error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    await _removeJobs(
      ids,
      title: tr('删除 {0} 部剧？', [items.length]),
      message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
      action: tr('删除'),
      done: tr('已删除'),
    );
  }

  Widget? _downloadError(BuildContext context) {
    final error = widget.downloads.error;
    if (error == null) return null;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
        CineFilterPill(
          label: tr('重试'),
          onPressed: _busy ? null : () => _run(() async {}),
        ),
      ],
    );
  }

  Widget? _missingDownloads() {
    if (_selection != null || !widget.downloads.available) return null;
    final counts = widget.downloads.repository.missingSourceDownloads();
    if (counts.isEmpty) return null;
    final total = counts.values.fold(0, (sum, count) => sum + count);
    final label = tr('管理失效站源的下载（{0} 集）', [total]);
    final manage = _busy ? null : () => _manageMissing(counts);
    return Center(
      child: CineFilterPill(label: label, onPressed: manage),
    );
  }

  Future<void> _manageMissing(Map<String, int> counts) async {
    final epoch = widget.store.profileEpoch;
    final sources = counts.keys.toList()..sort();
    final title = tr('选择要清理的站源');
    String label(String source) => tr('{0} · {1} 集', [source, counts[source]!]);
    final source = sources.length == 1
        ? sources.single
        : await showCineChoices<String>(
            context,
            title: title,
            choices: [for (final id in sources) CineChoice(id, label(id))],
            selected: '',
          );
    bool current() =>
        mounted &&
        !widget.store.locked &&
        widget.store.profile.admin &&
        widget.store.profileEpoch == epoch;
    if (source == null || !mounted || !current()) return;
    final count = counts[source]!;
    if (!await confirmRemoval(
          context,
          title: tr('删除站源 {0} 的 {1} 集下载？', [source, count]),
          message: tr('站源恢复后可重新查看这些下载。删除会同时清除已下载的视频、缓存弹幕和未完成的任务，无法撤销。'),
          action: tr('删除'),
        ) ||
        !current()) {
      return;
    }
    await _run(() async {
      await widget.downloads.repository.removeMissingDownloads(source, count);
      if (mounted && current()) showMessage(context, tr('已删除'));
    });
  }

  void _openJob(DownloadJob job) {
    if (job.state == 'failed' && job.error.isNotEmpty) {
      _collectionJobError(job);
      return;
    }
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: job.drama),
    );
  }
}

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return tr('约剩 {0} 秒', [seconds]);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return tr('约剩 {0} 分 {1} 秒', [minutes, seconds % 60]);
  return tr('约剩 {0} 小时 {1} 分', [minutes ~/ 60, minutes % 60]);
}

class _CineDownloadJobCard extends StatefulWidget {
  const _CineDownloadJobCard({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.onTap,
    required this.onSelect,
    required this.onControl,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final VoidCallback onTap;
  final VoidCallback? onSelect;
  final VoidCallback? onControl;

  @override
  State<_CineDownloadJobCard> createState() => _CineDownloadJobCardState();
}

class _CineDownloadJobCardState extends State<_CineDownloadJobCard> {
  final _clock = Stopwatch()..start();
  Timer? _expiry;
  int _lastSample = 0;
  int? _sampleBytes;
  int _bytesPerSecond = 0;

  @override
  void didUpdateWidget(_CineDownloadJobCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final job = widget.job;
    final previous = oldWidget.job;
    if (identical(job, previous)) return;
    final now = _clock.elapsedMilliseconds;
    if (job.id != previous.id ||
        job.state != 'downloading' ||
        previous.state != 'downloading' ||
        job.bytes < previous.bytes) {
      _expiry?.cancel();
      _lastSample = now;
      _sampleBytes = job.bytes;
      _bytesPerSecond = 0;
      return;
    }
    final elapsed = now - _lastSample;
    final baseline = _sampleBytes ??= previous.bytes;
    final bytes = job.bytes - baseline;
    if (elapsed < 250 || bytes == 0) return;
    _bytesPerSecond = (bytes * 1000 / elapsed).round();
    _lastSample = now;
    _sampleBytes = job.bytes;
    _expiry?.cancel();
    _expiry = Timer(const Duration(seconds: 5), () {
      _lastSample = _clock.elapsedMilliseconds;
      _sampleBytes = widget.job.bytes;
      setState(() => _bytesPerSecond = 0);
    });
  }

  @override
  void dispose() {
    _clock.stop();
    _expiry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final conversion = widget.conversion;
    final progress = job.converting ? conversion : job.progress;
    final state = [
      job.stateLabel,
      if ((downloading || job.converting) && progress != null)
        '${(progress * 100).round()}%',
    ].join(' · ');
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ => [
        if (job.total > 0)
          '${formatBytes(job.bytes)} / ${formatBytes(job.total)}'
        else if (job.bytes > 0)
          formatBytes(job.bytes),
        if (downloading && _bytesPerSecond > 0)
          formatNetworkSpeed(_bytesPerSecond),
      ].join(' · '),
    };
    return _CineTransferCard(
      drama: job.drama,
      title: job.drama.title,
      meta: tr('第 {0} 集', [job.episode.number]),
      state: state,
      detail: detail,
      progress: progress,
      active: downloading || job.converting,
      failed: failed,
      selected: widget.selected,
      onTap: widget.onTap,
      onLongPress: widget.onSelect,
      action: widget.selected != null || !(job.active || job.resumable)
          ? null
          : CineRoundAction(
              icon: failed
                  ? Icons.refresh_rounded
                  : job.active
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              label: failed
                  ? tr('重试')
                  : job.active
                  ? tr('暂停')
                  : tr('继续'),
              onPressed: widget.onControl,
            ),
    );
  }
}

class _CineTransferCard extends StatelessWidget {
  const _CineTransferCard({
    super.key,
    required this.drama,
    required this.title,
    required this.state,
    required this.detail,
    required this.active,
    required this.failed,
    this.meta,
    this.progress,
    this.selected,
    this.onTap,
    this.onLongPress,
    this.action,
  });
  final Drama drama;
  final String title;
  final String? meta;
  final String state;
  final String detail;
  final bool active;
  final bool failed;
  final double? progress;
  final bool? selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final source = SourceSite.byId(drama.source).name;
    final body = Row(
      spacing: 10,
      children: [
        SizedBox(
          width: 46,
          height: 66,
          child: CinePosterFrame(
            borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
            child: DramaCover(
              drama: drama,
              radius: 0,
              details: false,
              adaptiveDecode: true,
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              Text(
                title,
                style: design.cardTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (meta case final label?)
                Wrap(
                  spacing: 4,
                  runSpacing: 3,
                  children: [
                    CineBadge(label: label),
                    CineBadge(label: source, tone: CineBadgeTone.source),
                  ],
                ),
              LinearProgressIndicator(
                value: progress ?? (active ? null : 0.0),
                minHeight: 4,
                color: active ? colors.primary : colors.outline,
                borderRadius: cinePillRadius,
                stopIndicatorColor: Colors.transparent,
              ),
              Text(
                state,
                style: design.meta.copyWith(
                  color: failed
                      ? colors.error
                      : active
                      ? colors.primary
                      : design.textSecondary,
                ),
              ),
              if (detail.isNotEmpty)
                Text(
                  detail,
                  style: design.meta,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        if (selected case final selected?)
          Icon(
            selected
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            color: selected ? colors.primary : design.textSecondary,
            size: CineIconSize.regular,
          ),
      ],
    );
    return CineGroupedCard(
      padding: const EdgeInsets.all(8),
      borderColor: selected == true ? colors.primary : null,
      child: Row(
        spacing: 5,
        children: [
          Expanded(
            child: onTap == null
                ? body
                : CinePressable(
                    expand: true,
                    checked: selected,
                    semanticLabel: [
                      title,
                      ?meta,
                      source,
                      state,
                      if (detail.isNotEmpty) detail,
                    ].join(tr('，')),
                    onTap: onTap,
                    onLongPress: onLongPress,
                    haptic: selected == null
                        ? CineHaptic.light
                        : CineHaptic.selection,
                    child: body,
                  ),
          ),
          ?action,
        ],
      ),
    );
  }
}
