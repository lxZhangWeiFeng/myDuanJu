part of '../../history/history_page.dart';

extension _AndroidHistoryPresentation on _HistoryPageState {
  Widget _androidHistory(BuildContext context, _View view) {
    final selection = view.selection;
    final ids = _ids(view);
    final all =
        selection != null && ids.isNotEmpty && selection.length == ids.length;
    final periods = groupWatchHistory(view.shown, now: DateTime.now());
    final missing = missingSourceHint(
      widget.store.missingSourceRecords().history,
      tr('条观看记录'),
    );
    return CinePageFrame(
      title: tr('观看记录'),
      count: view.history.length,
      back: !widget.root,
      search: view.history.isEmpty ? null : _query,
      searchHint: tr('搜索观看记录'),
      actions: [
        if (selection != null)
          CineRoundAction(
            icon: Icons.done_rounded,
            label: tr('完成'),
            onPressed: _finishEditing,
          )
        else if (view.history.isNotEmpty) ...[
          CineRoundAction(
            icon: Icons.check_box_outlined,
            label: tr('编辑'),
            onPressed: ids.isEmpty ? null : _startEditing,
          ),
          CineRoundAction(
            icon: Icons.delete_outline_rounded,
            label: tr('清空'),
            onPressed: ids.isEmpty ? null : () => _remove(ids, clear: true),
          ),
        ],
      ],
      batch: selection == null
          ? null
          : CineBatchBar(
              label: tr('已选 {0} 条', [selection.length]),
              actions: [
                CineFilterPill(
                  label: all ? tr('取消全选') : tr('全选'),
                  onPressed: ids.isEmpty
                      ? null
                      : () => _setAndroidSelection(all ? {} : ids),
                ),
                if (selection.isNotEmpty && !all)
                  CineFilterPill(
                    label: tr('反选'),
                    onPressed: () =>
                        _setAndroidSelection(ids.difference(selection)),
                  ),
                CineActionPill(
                  label: tr('删除'),
                  icon: Icons.delete_outline_rounded,
                  danger: true,
                  onPressed: selection.isEmpty
                      ? null
                      : () => _remove(selection, clear: false),
                ),
              ],
            ),
      body: (context, top, bottom, inset) => LayoutBuilder(
        builder: (context, box) {
          final pad = isAndroidPadUi(context) && box.maxWidth >= 600;
          final scaler = MediaQuery.textScalerOf(context);
          final cardHeight =
              40 +
              scaler.scale(13.5) * 2.64 +
              scaler.scale(10) * 1.2 +
              scaler.scale(11.5) * 1.3;
          Widget block(Widget child) => SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
              child: child,
            ),
          );
          Widget card(WatchEntry entry) {
            final id = entry.drama.id;
            return _AndroidHistoryCard(
              key: ValueKey(id),
              entry: entry,
              selected: selection?.contains(id),
              onLongPress: selection == null ? () => _toggle(id) : null,
              onTap: selection != null
                  ? () => _toggle(id)
                  : () => openPage<void>(
                      context,
                      (_) =>
                          DetailPage(store: widget.store, drama: entry.drama),
                    ),
            );
          }

          return CineCollectionScroll(
            top: top,
            bottom: bottom,
            slivers: [
              if (widget.store.incognitoBrowse != 'off')
                block(
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: CineBadge(
                      label: tr('无痕浏览'),
                      icon: Icons.visibility_off_outlined,
                      tone: CineBadgeTone.accent,
                    ),
                  ),
                ),
              if (view.sources.length >= 2)
                block(
                  CineSourcePills(
                    sources: view.sources,
                    selected: view.source,
                    onSelect: _setAndroidSource,
                  ),
                ),
              if (missing != null && view.history.isNotEmpty)
                block(CineNotice(message: missing)),
              if (view.shown.isEmpty)
                block(
                  CineEmptyState(
                    title: view.history.isEmpty ? tr('还没有观看记录') : tr('没有匹配的记录'),
                    icon: view.history.isEmpty
                        ? Icons.history_rounded
                        : Icons.search_off_rounded,
                    description: view.history.isEmpty ? missing ?? '' : '',
                  ),
                ),
              for (final MapEntry(key: period, value: entries)
                  in periods.entries) ...[
                block(
                  CineSectionHeader(title: period.label, count: entries.length),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset, 14),
                  sliver: pad
                      ? SliverGrid.builder(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 8,
                                mainAxisExtent: cardHeight.clamp(
                                  112.0,
                                  double.infinity,
                                ),
                              ),
                          itemCount: entries.length,
                          itemBuilder: (context, index) => card(entries[index]),
                        )
                      : SliverList.separated(
                          itemCount: entries.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) => card(entries[index]),
                        ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _AndroidHistoryCard extends StatelessWidget {
  const _AndroidHistoryCard({
    super.key,
    required this.entry,
    required this.onTap,
    required this.selected,
    this.onLongPress,
  });
  final WatchEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final source = SourceSite.byId(entry.drama.source).name;
    final caption = cineWatchCaption(entry);
    final progress = cineWatchProgress(entry);
    final percent = '${(progress * 100).round()}%';
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));
    return CinePressable(
      expand: true,
      borderRadius: radius,
      semanticLabel: '${entry.drama.title} · $source · $caption · $percent',
      selected: selected,
      haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
      onTap: onTap,
      onLongPress: onLongPress,
      child: CineGroupedCard(
        padding: const EdgeInsets.all(8),
        borderColor: selected == true ? colors.primary : null,
        child: Row(
          spacing: 10,
          children: [
            SizedBox(
              width: 64,
              height: 88,
              child: DramaCover(
                drama: entry.drama,
                radius: 10,
                details: false,
                adaptiveDecode: true,
              ),
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    entry.drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: design.cardTitle,
                  ),
                  CineBadge(label: source, tone: CineBadgeTone.source),
                  Row(
                    spacing: 6,
                    children: [
                      Expanded(
                        child: Text(
                          caption,
                          style: design.meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(percent, style: design.meta),
                    ],
                  ),
                  LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    borderRadius: cinePillRadius,
                    stopIndicatorColor: Colors.transparent,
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
                size: 19,
              ),
          ],
        ),
      ),
    );
  }
}
