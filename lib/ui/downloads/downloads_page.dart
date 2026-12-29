import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
import '../components/cine_pressable.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../player/player_status.dart' show formatNetworkSpeed;
import '../shell/app_shell.dart';
import '../shell/shell_metrics.dart';
import '../theme/app_design.dart';
import '../widgets/desktop_content.dart';
import '../theme/motion.dart';
import '../widgets/copy_feedback.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

part '../android/pages/android_downloads_page.dart';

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
  final _enteredJobs = <Object>{};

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

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    final downloads = widget.downloads;
    final epoch = widget.store.profileEpoch;
    setState(() => _busy = true);
    String? failure;
    try {
      await action();
    } catch (error) {
      failure = '$error';
    } finally {
      try {
        await downloads.refresh();
        failure ??= downloads.error;
      } catch (error) {
        failure ??= '$error';
      } finally {
        if (mounted) setState(() => _busy = false);
      }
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
    final epoch = widget.store.profileEpoch;
    if (task.state == MergeState.running &&
        !await confirmRemoval(
          context,
          title: tr('取消正在运行的合并任务？'),
          message: tr('当前合并进度将丢失，原下载文件会保留。'),
          action: tr('取消合并'),
        )) {
      return;
    }
    if (mounted && widget.store.profileEpoch == epoch && !widget.store.locked) {
      widget.merges.cancel(task);
    }
  }

  Future<void> _cancel(Set<String> ids) async {
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('取消下载 {0} 集？', [ids.length]),
          message: tr('已下载的部分会一起删除。'),
          action: tr('取消下载'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: tr('已取消下载')));
    if (mounted) setState(() => _selection = null);
  }

  _View _viewFor(int index) {
    final jobs = widget.downloads.jobs;
    final sources = index == 2
        ? const <SourceSite>[]
        : downloadSources(
            index == 0
                ? pendingDownloads(jobs)
                : [
                    for (final job in jobs)
                      if (job.completed) job,
                  ],
          );
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    bool shown(Drama drama) => source.isEmpty || drama.source == source;
    final pending = [
      for (final job in pendingDownloads(jobs))
        if (shown(job.drama)) job,
    ];
    final downloaded = [
      for (final drama in downloadedDramas(jobs))
        if (shown(drama.drama)) drama,
    ];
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

  Widget _body(BuildContext context, _View view, double inset) {
    if (!widget.downloads.available) {
      return StatusView(
        title: tr('当前用户没有下载权限'),
        icon: Icons.lock_outline_rounded,
      );
    }
    final index = _tabs.index;
    Widget page(int tab) {
      final current = tab == index ? view : _viewFor(tab);
      return switch (tab) {
        0 => _pendingList(context, current, inset),
        1 => _downloadedGrid(context, current, inset),
        _ => _mergeList(context, inset),
      };
    }

    final touch = switch (AppScope.formFactorOf(context)) {
      FormFactor.phone || FormFactor.pad => true,
      FormFactor.window || FormFactor.television => false,
    };
    if (!touch) return page(index);
    return TabBarView(
      controller: _tabs,
      physics: _selection == null ? null : const NeverScrollableScrollPhysics(),
      children: [for (var tab = 0; tab < _tabs.length; tab++) page(tab)],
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
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      if (isAndroidUi(context)) {
        return _guardEdit(_androidDownloads(context, index, view));
      }
      return _guardEdit(
        AppScope.formFactorOf(context) == FormFactor.phone
            ? _phone(context, view)
            : _wide(context, view),
      );
    },
  );

  Widget _guardEdit(Widget child) => PopScope(
    canPop: _selection == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _setSelection(null);
    },
    child: child,
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: CineRadius.radiusPanel,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(label))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: CineIconSize.md),
                label: Text(label),
              ),
      );

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      tr('全部暂停'),
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      tr('全部继续'),
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view, {bool icon = true}) => _textButton(
    tr('编辑'),
    _editable(view) ? () => setState(() => _selection = {}) : null,
    icon: icon ? Icons.check_box_outlined : null,
  );

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Widget _clearMerges({bool icon = true}) => _textButton(
    tr('清除已结束'),
    widget.merges.tasks.any((task) => task.finished)
        ? widget.merges.clearFinished
        : null,
    icon: icon ? Icons.clear_all_rounded : null,
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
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
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('删除 {0} 部剧？', [items.length]),
          message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: tr('已删除')));
    if (mounted) setState(() => _selection = null);
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [_mergeSelectedButton(view), _removeSelectedButton(view)]
      : [_cancelButton(view)];

  Widget _removeSelectedButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: CineRadius.radiusPanel,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _removeSelected(view),
        icon: const Icon(Icons.delete_outline_rounded, size: CineIconSize.md),
        label: Text(tr('删除')),
      ),
    );
  }

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return FocusRing(
      radius: CineRadius.radiusPanel,
      child: FilledButton.icon(
        onPressed: selection.isEmpty || _busy
            ? null
            : () => _mergeSelected(view),
        icon: const Icon(Icons.merge_rounded, size: CineIconSize.md),
        label: Text(
          selection.isEmpty ? tr('合并') : tr('各自合并 {0} 部', [selection.length]),
        ),
      ),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: CineRadius.radiusPanel,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty || _busy ? null : () => _cancel(selection),
        icon: const Icon(Icons.close_rounded, size: CineIconSize.md),
        label: Text(tr('取消下载')),
      ),
    );
  }

  Widget _tabBar(double inset) {
    final pending = pendingDownloads(widget.downloads.jobs).length;
    final downloaded = downloadedDramas(widget.downloads.jobs).length;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelStyle: AppDesign.of(
          context,
        ).cardTitle.copyWith(fontWeight: FontWeight.w700),
        unselectedLabelStyle: AppDesign.of(
          context,
        ).cardTitle.copyWith(fontWeight: FontWeight.w500),
        tabs: [
          Tab(text: pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending])),
          Tab(text: downloaded == 0 ? tr('已下载') : tr('已下载 {0}', [downloaded])),
          Tab(
            text: widget.merges.active == 0
                ? tr('合并')
                : tr('合并 {0}', [widget.merges.active]),
          ),
        ],
      ),
    );
  }

  Widget _wifiNotice() {
    if (!widget.downloads.networkBlocked) return const SizedBox.shrink();
    final color = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.errorContainer,
        borderRadius: BorderRadius.circular(CineRadius.radiusControl),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_off_rounded, color: color.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr('当前为移动网络，已按仅 Wi-Fi 设置暂停下载'),
              style: TextStyle(color: color.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _downloadError(BuildContext context) {
    final error = widget.downloads.error;
    if (error == null) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
          TextButton(
            onPressed: _busy ? null : () => _run(() async {}),
            child: Text(tr('重试')),
          ),
        ],
      ),
    );
  }

  Widget? _missingDownloads(BuildContext context) {
    if (_selection != null || !widget.downloads.available) return null;
    final counts = widget.downloads.repository.missingSourceDownloads();
    if (counts.isEmpty) return null;
    final total = counts.values.fold(0, (sum, count) => sum + count);
    final label = tr('管理失效站源的下载（{0} 集）', [total]);
    final manage = _busy ? null : () => _manageMissing(counts);
    return Center(
      child: isAndroidUi(context)
          ? CineFilterPill(label: label, onPressed: manage)
          : _textButton(label, manage),
    );
  }

  Future<void> _manageMissing(Map<String, int> counts) async {
    final epoch = widget.store.profileEpoch;
    final sources = counts.keys.toList()..sort();
    final title = tr('选择要清理的站源');
    String label(String source) => tr('{0} · {1} 集', [source, counts[source]!]);
    final source = sources.length == 1
        ? sources.single
        : isAndroidUi(context)
        ? await showCineChoices<String>(
            context,
            title: title,
            choices: [for (final id in sources) CineChoice(id, label(id))],
            selected: '',
          )
        : await showDialog<String>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final id in sources)
                      _textButton(label(id), () => Navigator.pop(dialog, id)),
                  ],
                ),
              ),
              actions: [_textButton(tr('取消'), () => Navigator.pop(dialog))],
            ),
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

  Widget _phone(BuildContext context, _View view) {
    final selection = view.selection;
    return Scaffold(
      appBar: selection == null
          ? AppBar(
              title: Text(tr('下载')),
              actions: [
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  IconButton(
                    tooltip: tr('全部暂停'),
                    onPressed: view.pending.any((job) => job.active) && !_busy
                        ? () => _controlAll('pause', [
                            for (final job in view.pending)
                              if (job.active) job,
                          ])
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                  IconButton(
                    tooltip: tr('全部继续'),
                    onPressed:
                        view.pending.any((job) => job.resumable) && !_busy
                        ? () => _controlAll('resume', [
                            for (final job in view.pending)
                              if (job.resumable) job,
                          ])
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                  _editButton(view, icon: false),
                ],
                if (_downloadedTab && view.downloaded.isNotEmpty)
                  _editButton(view, icon: false),
                if (_mergeTab) _clearMerges(icon: false),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(4),
              ),
            )
          : AppBar(
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _wifiNotice(),
            if (!_mergeTab) ?_downloadError(context),
            if (!_mergeTab) ?_missingDownloads(context),
            _chipsSlot(context, _sourceChips(view, inset: 16, scroll: true)),
            Expanded(child: _body(context, view, 16)),
          ],
        ),
      ),
      bottomNavigationBar: selection == null
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                border: Border(
                  top: BorderSide(
                    color: Theme.of(
                      context,
                    ).colorScheme.outlineVariant.withValues(alpha: 0.45),
                    width: 0.5,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    height: 48,
                    child: Row(
                      spacing: 12,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final action in _selectionActions(view))
                          Expanded(child: action),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _wide(BuildContext context, _View view) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final margin = desktopContentMargin(context, constraints.maxWidth);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: margin),
                child: _wideHeader(context, view),
              ),
              Expanded(child: _body(context, view, 24 + margin)),
            ],
          );
        },
      ),
    ),
  );

  Widget _wideHeader(BuildContext context, _View view) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _wifiNotice(),
      if (!_mergeTab) ?_downloadError(context),
      if (!_mergeTab) ?_missingDownloads(context),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 24, 8),
        child: SizedBox(
          height: 48,
          child: Row(
            spacing: 8,
            children: [
              ToggleIconSwitcher(
                child: view.selection == null
                    ? const BackButton(key: ValueKey('back'))
                    : IconButton(
                        key: const ValueKey('close'),
                        tooltip: tr('退出编辑'),
                        onPressed: () => setState(() => _selection = null),
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
              Expanded(
                child: Semantics(
                  header: true,
                  child: FadeSwitcher(
                    duration: Motion.short,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      view.selection == null
                          ? tr('下载')
                          : _selectedTitle(view.selection!),
                      key: ValueKey(view.selection == null),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineMedium
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
              if (view.selection != null || _editable(view) || _mergeTab)
                FadeSwitcher(
                  duration: Motion.short,
                  alignment: AlignmentDirectional.centerEnd,
                  child: view.selection != null
                      ? Row(
                          key: const ValueKey('editing'),
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            _selectAll(view),
                            ..._selectionActions(view),
                            _textButton(
                              tr('完成'),
                              () => setState(() => _selection = null),
                            ),
                          ],
                        )
                      : _pendingTab && view.pending.isNotEmpty
                      ? Row(
                          key: const ValueKey('normal'),
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            _pauseAll(view),
                            _resumeAll(view),
                            _editButton(view),
                          ],
                        )
                      : _downloadedTab && view.downloaded.isNotEmpty
                      ? KeyedSubtree(
                          key: const ValueKey('downloaded'),
                          child: _editButton(view),
                        )
                      : _mergeTab
                      ? KeyedSubtree(
                          key: const ValueKey('merges'),
                          child: _clearMerges(),
                        )
                      : const SizedBox.shrink(key: ValueKey('none')),
                ),
            ],
          ),
        ),
      ),
      _tabBar(24),
      const SizedBox(height: 8),
      _chipsSlot(context, _sourceChips(view, inset: 24)),
    ],
  );

  Widget _chipsSlot(BuildContext context, Widget? chips) => AnimatedSize(
    duration: Motion.of(context, Motion.short),
    curve: Motion.standard,
    alignment: Alignment.topCenter,
    child: chips ?? const SizedBox(width: double.infinity),
  );

  Widget? _sourceChips(
    _View view, {
    required double inset,
    bool scroll = false,
  }) {
    if (view.sources.length < 2) return null;
    Widget chip(String id, String label) => FocusRing(
      radius: CineRadius.radiusBadge,
      child: ChoiceChip(
        key: ValueKey('download-source-$id'),
        label: Text(label),
        showCheckmark: false,
        selected: view.source == id,
        onSelected: (_) {
          if (view.source != id) unawaited(HapticFeedback.selectionClick());
          setState(() => _sources[_tabs.index] = id);
        },
      ),
    );
    final chips = [
      chip('', tr('全部')),
      for (final site in view.sources) chip(site.id, site.name),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _pendingList(BuildContext context, _View view, double inset) =>
      FadeSwitcher(
        scale: true,
        child: KeyedSubtree(
          key: ValueKey(view.pending.isEmpty),
          child: _pendingBody(context, view, inset),
        ),
      );

  Widget _pendingBody(BuildContext context, _View view, double inset) {
    if (view.pending.isEmpty) {
      return StatusView(title: tr('没有正在下载的剧集'), icon: Icons.download_rounded);
    }
    final counts = <String, int>{};
    for (final job in view.pending) {
      counts[job.state] = (counts[job.state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in [
        ('downloading', tr('下载中')),
        ('converting', tr('处理中')),
        ('queued', tr('等待')),
        ('paused', tr('已暂停')),
        ('failed', tr('失败')),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    final failed = view.pending.where((job) => job.state == 'failed').toList();
    final bottomPad = math.max(
      32.0 + MediaQuery.paddingOf(context).bottom,
      ShellMetrics.bottomClearanceOf(context),
    );
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, bottomPad),
      itemCount: view.pending.length + 1,
      separatorBuilder: (_, index) => SizedBox(height: index == 0 ? 4 : 8),
      itemBuilder: (context, index) => index == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    summary,
                    style: AppDesign.of(context).meta.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (failed.isNotEmpty && view.selection == null)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _controlAll('resume', failed),
                      child: Text(tr('仅重试失败')),
                    ),
                ],
              ),
            )
          : EnterOnce(
              key: ValueKey(view.pending[index - 1].id),
              id: view.pending[index - 1].id,
              played: _enteredJobs,
              index: index - 1,
              child: _JobRow(
                key: ValueKey(view.pending[index - 1].id),
                job: view.pending[index - 1],
                conversion: widget.converter.progressOf(
                  view.pending[index - 1].id,
                ),
                selected: view.selection?.contains(view.pending[index - 1].id),
                busy: _busy,
                onToggle: () {
                  unawaited(HapticFeedback.selectionClick());
                  _toggle(view.pending[index - 1].id);
                },
                onSelect: () {
                  unawaited(HapticFeedback.mediumImpact());
                  setState(() => _selection = {view.pending[index - 1].id});
                },
                onOpen: () => _openJob(view.pending[index - 1]),
                onControl: () => _control(view.pending[index - 1]),
              ),
            ),
    );
  }

  void _openJob(DownloadJob job) {
    if (job.state == 'failed' && job.error.isNotEmpty) {
      if (isAndroidUi(context)) {
        _androidJobError(job);
        return;
      }
      unawaited(
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(tr('第 {0} 集下载失败', [job.episode.number])),
            content: SelectableText(job.error),
            actions: [
              TextButton(
                onPressed: () {
                  unawaited(
                    copyWithFeedback(context, job.error, tr('已复制错误信息')),
                  );
                },
                child: Text(tr('复制')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('关闭')),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.pop(context);
                  _control(job);
                },
                child: Text(tr('重试')),
              ),
            ],
          ),
        ),
      );
      return;
    }
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: job.drama),
    );
  }

  Widget _mergeList(BuildContext context, double inset) {
    final tasks = widget.merges.tasks.reversed.toList();
    if (tasks.isEmpty) {
      return StatusView(
        title: tr('没有合并任务'),
        message: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
        icon: Icons.merge_rounded,
      );
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        inset,
        12,
        inset,
        math.max(
          32 + MediaQuery.paddingOf(context).bottom,
          ShellMetrics.bottomClearanceOf(context),
        ),
      ),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => _MergeRow(
        key: ValueKey(tasks[index].id),
        task: tasks[index],
        onCancel: () => _cancelMerge(tasks[index]),
      ),
    );
  }

  (int, double, double) _grid(BuildContext context, double width) {
    if (AppScope.formFactorOf(context) == FormFactor.phone) return (3, 10, 20);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final minimum = desktop ? 140.0 : 120.0;
    final gap = desktop ? 18.0 : 16.0;
    final columns = ((width + gap) / (minimum + gap)).floor().clamp(1, 99);
    return (columns, gap, desktop ? 22 : 20);
  }

  Widget _downloadedGrid(BuildContext context, _View view, double inset) =>
      FadeSwitcher(
        scale: true,
        child: KeyedSubtree(
          key: ValueKey(view.downloaded.isEmpty),
          child: _downloadedBody(context, view, inset),
        ),
      );

  Widget _downloadedBody(BuildContext context, _View view, double inset) {
    if (view.downloaded.isEmpty) {
      return StatusView(
        title: tr('没有下载完成的剧集'),
        icon: Icons.download_done_rounded,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - inset * 2;
        final (columns, gap, runGap) = _grid(context, width);
        final tile = (width - gap * (columns - 1)) / columns;
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(
            inset,
            12,
            inset,
            math.max(
              32 + MediaQuery.paddingOf(context).bottom,
              ShellMetrics.bottomClearanceOf(context),
            ),
          ),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: runGap,
            mainAxisExtent: ProgressPoster.extentFor(context, tile),
          ),
          itemCount: view.downloaded.length,
          itemBuilder: (context, index) {
            final item = view.downloaded[index];
            return Focus(
              key: ValueKey(item.drama.id),
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, event) =>
                  wrapGridRow(index, columns, view.downloaded.length, event),
              child: ProgressPoster(
                drama: item.drama,
                width: tile,
                progress: null,
                caption: tr('{0} 集 · {1}', [
                  item.episodes.length,
                  formatBytes(item.bytes),
                ]),
                tag: SourceSite.byId(item.drama.source).name,
                badge: item.pending > 0 ? tr('{0} 集下载中', [item.pending]) : null,
                selected: view.selection?.contains(item.drama.id),
                onTap: view.selection != null
                    ? () {
                        unawaited(HapticFeedback.selectionClick());
                        _toggle(item.drama.id);
                      }
                    : () => openPage<void>(
                        context,
                        (_) => DownloadedDramaPage(
                          store: widget.store,
                          downloads: widget.downloads,
                          merges: widget.merges,
                          drama: item.drama,
                        ),
                      ),
                onMore: view.selection == null
                    ? () {
                        unawaited(HapticFeedback.mediumImpact());
                        setState(() => _selection = {item.drama.id});
                      }
                    : null,
              ),
            );
          },
        );
      },
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    super.key,
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onOpen,
    required this.onControl,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onOpen;
  final VoidCallback onControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => job.error,
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = AppDesign.of(
      context,
    ).meta.copyWith(color: colors.onSurfaceVariant);
    final title = tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]);
    return Semantics(
      label: [title, state, if (detail.isNotEmpty) detail].join(tr('，')),
      checked: selected,
      child: FocusRing(
        radius: CineRadius.radiusCard,
        child: Material(
          color: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CineRadius.radiusCard),
            side: selected == true
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: selected == null ? onOpen : onToggle,
            onLongPress: selected == null ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    Checkbox(value: selected, onChanged: (_) => onToggle()),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      adaptiveDecode: true,
                      drama: job.drama,
                      radius: CineRadius.radiusBadge,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  job.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppDesign.of(context).cardTitle,
                                ),
                              ),
                              Text(
                                tr('第 {0} 集', [job.episode.number]),
                                style: AppDesign.of(
                                  context,
                                ).body.copyWith(color: colors.onSurfaceVariant),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: job.converting ? converted : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                state,
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    FocusRing(
                      radius: CineRadius.radiusPanel,
                      child: IconButton.filledTonal(
                        tooltip: failed
                            ? tr('重试')
                            : job.active
                            ? tr('暂停')
                            : tr('继续'),
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.refresh_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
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

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return tr('约剩 {0} 秒', [seconds]);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return tr('约剩 {0} 分 {1} 秒', [minutes, seconds % 60]);
  return tr('约剩 {0} 小时 {1} 分', [minutes ~/ 60, minutes % 60]);
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({super.key, required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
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
    final secondary = AppDesign.of(
      context,
    ).meta.copyWith(color: colors.onSurfaceVariant);
    return Semantics(
      label: [
        task.fileName,
        state,
        if (detail.isNotEmpty) detail,
      ].join(tr('，')),
      child: Material(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(CineRadius.radiusCard),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(
                  drama: task.drama,
                  radius: CineRadius.radiusBadge,
                  details: false,
                  adaptiveDecode: true,
                ),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppDesign.of(context).cardTitle,
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            state,
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  radius: CineRadius.radiusPanel,
                  child: IconButton.filledTonal(
                    tooltip: tr('取消合并'),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
