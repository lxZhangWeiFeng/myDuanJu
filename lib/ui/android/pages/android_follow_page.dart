part of '../../follow/follow_page.dart';

extension _AndroidFollowPresentation on _FollowPageState {
  Widget _androidFollow(BuildContext context, _View view) {
    final selection = view.selection;
    final ids = _ids(view);
    final all =
        selection != null && ids.isNotEmpty && ids.length == selection.length;
    final updated = view.shown.where((entry) => entry.hasUpdates).toList();
    final rest = view.shown.where((entry) => !entry.hasUpdates).toList();
    final missing = missingSourceHint(
      widget.store.missingSourceRecords().follows,
      tr('部追剧'),
    );
    return CinePageFrame(
      title: tr('追剧'),
      count: view.follows.length,
      search: view.follows.isEmpty ? null : _query,
      searchHint: tr('搜索追剧'),
      actions: [
        if (selection != null)
          CineRoundAction(
            icon: Icons.done_rounded,
            label: tr('完成'),
            onPressed: _finishEditing,
          )
        else if (view.follows.isNotEmpty)
          CineRoundAction(
            icon: Icons.check_box_outlined,
            label: tr('编辑'),
            onPressed: view.shown.isEmpty ? null : _startEditing,
          ),
      ],
      batch: selection == null
          ? null
          : CineBatchBar(
              label: tr('已选择 {0} 部', [selection.length]),
              actions: [
                CineFilterPill(
                  label: all ? tr('取消全选') : tr('全选'),
                  onPressed: ids.isEmpty
                      ? null
                      : () => _setAndroidSelection(all ? {} : ids),
                ),
                CineActionPill(
                  label: tr('取消追剧'),
                  icon: Icons.bookmark_remove_outlined,
                  danger: true,
                  onPressed: selection.isEmpty
                      ? null
                      : () => _unfollow(
                          view.shown
                              .where((entry) => selection.contains(entry.key))
                              .toList(),
                        ),
                ),
              ],
            ),
      body: (context, top, bottom, inset) => LayoutBuilder(
        builder: (context, box) {
          final colors = Theme.of(context).colorScheme;
          final design = AppDesign.of(context);
          final width = box.maxWidth - inset * 2;
          final columns = isCinePadLayout(context, width: box.maxWidth)
              ? (width / 138).floor().clamp(3, 8)
              : width < 285
              ? 2
              : 3;
          const gap = 8.0;
          final tile = (width - gap * (columns - 1)) / columns;
          Widget block(Widget child, {double top = 0, double bottom = 8}) =>
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, top, inset, bottom),
                  child: child,
                ),
              );
          return CineCollectionScroll(
            top: top,
            bottom: bottom,
            slivers: [
              if (view.sources.length >= 2)
                block(
                  CineSourcePills(
                    sources: view.sources,
                    selected: view.source,
                    onSelect: _setAndroidSource,
                  ),
                ),
              if (view.follows.isNotEmpty)
                block(
                  CinePillRibbon(
                    label: tr('追剧状态'),
                    children: [
                      for (final status in FollowStatus.values)
                        CineFilterPill(
                          label: switch (status) {
                            FollowStatus.all => tr('全部'),
                            FollowStatus.updated => tr('有更新 ({0})', [
                              view.updateCount,
                            ]),
                            FollowStatus.unfinished => tr('未看完'),
                            FollowStatus.finished => tr('已看完'),
                          },
                          selected: _status == status,
                          onPressed: () => _setAndroidStatus(status),
                        ),
                    ],
                  ),
                ),
              if (missing != null && view.follows.isNotEmpty)
                block(CineNotice(message: missing)),
              if (view.shown.isEmpty)
                block(
                  CineEmptyState(
                    title: view.follows.isEmpty ? tr('还没有追剧') : tr('没有匹配的追剧'),
                    icon: view.follows.isEmpty
                        ? Icons.bookmark_border_rounded
                        : Icons.search_off_rounded,
                    description: view.follows.isEmpty
                        ? missing ??
                              (widget.store.canBrowse
                                  ? ''
                                  : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
                        : '',
                  ),
                ),
              for (final (label, entries, highlighted) in [
                (tr('有更新'), updated, true),
                (tr('其他追剧'), rest, false),
              ])
                if (entries.isNotEmpty) ...[
                  block(
                    highlighted
                        ? CineGroupedCard(
                            color: Color.alphaBlend(
                              colors.primary.withValues(alpha: .13),
                              design.surfaceCard,
                            ),
                            borderColor: colors.primary.withValues(alpha: .35),
                            padding: const EdgeInsets.all(10),
                            child: CineSectionHeader(
                              title: label,
                              count: entries.length,
                            ),
                          )
                        : CineSectionHeader(
                            title: label,
                            count: entries.length,
                          ),
                    top: 8,
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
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
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final drama = entry.displayDrama;
                        final watch = widget.store.watched(drama.id);
                        return CineLibraryPoster(
                          key: ValueKey(entry.key),
                          drama: drama,
                          caption: entry.isSeries
                              ? [
                                  tr('共{0}季', [entry.seasonCount]),
                                  if (entry.watchingSeason case final season?)
                                    tr('在看第{0}季', [season]),
                                ].join(' · ')
                              : entry.finished
                              ? tr('已看完')
                              : watch == null
                              ? tr('未观看')
                              : cineWatchCaption(watch),
                          meta: SourceSite.byId(drama.source).name,
                          badge: entry.updateBadge,
                          progress: cineWatchProgress(watch),
                          highlighted: highlighted,
                          selected: selection?.contains(entry.key),
                          onTap: selection == null
                              ? () => _open(entry)
                              : () => _toggle(entry.key),
                          onLongPress: selection == null
                              ? () => _toggle(entry.key)
                              : null,
                        );
                      },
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
