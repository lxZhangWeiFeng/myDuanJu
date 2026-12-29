part of '../../downloads/downloads_page.dart';

extension _AndroidDownloadsPresentation on _DownloadsPageState {
  Widget _androidDownloads(BuildContext context, int index, _View view) {
    final available = widget.downloads.available;
    final selection = view.selection;
    final selected = selection?.isNotEmpty == true && !_busy;
    final jobs = widget.downloads.jobs;
    final pending = pendingDownloads(jobs).length;
    final archived = downloadedDramas(jobs).length;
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
              page: (page) {
                final model = page == index ? view : _viewFor(page);
                return CineCollectionScroll(
                  key: PageStorageKey(('android-downloads', page)),
                  primary: false,
                  top: top,
                  bottom: bottom,
                  slivers: [
                    if (widget.downloads.networkBlocked)
                      SliverToBoxAdapter(child: _wifiNotice()),
                    if (page != 2)
                      if (_downloadError(context) case final error?)
                        SliverToBoxAdapter(child: error),
                    if (page != 2)
                      if (_missingDownloads(context) case final action?)
                        _downloadBlock(inset, action),
                    if (model.sources.length >= 2)
                      _downloadBlock(
                        inset,
                        CineSourcePills(
                          sources: model.sources,
                          selected: model.source,
                          onSelect: (id) => _setSource(page, id),
                        ),
                      ),
                    switch (page) {
                      0 => _androidPending(context, model, inset),
                      1 => _androidArchive(context, model, inset),
                      _ => _androidMerge(context, inset),
                    },
                  ],
                );
              },
            ),
    );
  }

  Widget _downloadBlock(double inset, Widget child) => SliverToBoxAdapter(
    child: Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
      child: child,
    ),
  );

  Widget _androidPending(BuildContext context, _View view, double inset) {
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
              return _AndroidDownloadJobCard(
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

  Widget _androidArchive(BuildContext context, _View view, double inset) {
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
        final columns =
            isCinePadLayout(context, width: constraints.crossAxisExtent)
            ? (width / 138).floor().clamp(3, 8)
            : width < 285
            ? 2
            : 3;
        const gap = 8.0;
        final tile = (width - gap * (columns - 1)) / columns;
        return SliverMainAxisGroup(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: 10,
                  mainAxisExtent: CineLibraryPoster.extentFor(
                    context,
                    tile,
                    hasMeta: true,
                  ),
                ),
                itemCount: view.downloaded.length,
                itemBuilder: (context, index) {
                  final item = view.downloaded[index];
                  final id = item.drama.id;
                  final selection = view.selection;
                  return CineLibraryPoster(
                    key: ValueKey(id),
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
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _androidMerge(BuildContext context, double inset) {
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
                        onPressed: () => _cancelMerge(task),
                      ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _androidJobError(DownloadJob job) => unawaited(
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
}

class _AndroidDownloadJobCard extends StatefulWidget {
  const _AndroidDownloadJobCard({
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
  State<_AndroidDownloadJobCard> createState() =>
      _AndroidDownloadJobCardState();
}

class _AndroidDownloadJobCardState extends State<_AndroidDownloadJobCard> {
  final _clock = Stopwatch()..start();
  Timer? _expiry;
  int _lastSample = 0;
  int _bytesPerSecond = 0;

  @override
  void didUpdateWidget(_AndroidDownloadJobCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final job = widget.job;
    final previous = oldWidget.job;
    if (identical(job, previous)) return;
    final now = _clock.elapsedMilliseconds;
    final elapsed = now - _lastSample;
    _lastSample = now;
    _expiry?.cancel();
    _bytesPerSecond =
        job.state == 'downloading' &&
            previous.state == 'downloading' &&
            elapsed >= 250 &&
            job.bytes > previous.bytes
        ? ((job.bytes - previous.bytes) * 1000 / elapsed).round()
        : 0;
    if (_bytesPerSecond > 0) {
      _expiry = Timer(
        const Duration(seconds: 5),
        () => setState(() => _bytesPerSecond = 0),
      );
    }
  }

  @override
  void dispose() {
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
          child: DramaCover(
            drama: drama,
            radius: CineRadius.radiusBadge,
            details: false,
            adaptiveDecode: true,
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
