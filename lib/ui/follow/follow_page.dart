import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../follow_list.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_library_poster.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/filter_pills.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<Drama> follows,
  List<SourceSite> sources,
  String source,
  int updateCount,
  List<FollowEntry> shown,
  Set<String>? selection,
});

class FollowPage extends StatefulWidget {
  const FollowPage({
    super.key,
    required this.store,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  State<FollowPage> createState() => _FollowPageState();
}

class _FollowPageState extends State<FollowPage> {
  final _query = TextEditingController();
  final _editButton = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  var _status = FollowStatus.all;
  Set<String>? _selection;

  @override
  void dispose() {
    _query.dispose();
    _editButton.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) {
          revealFocus(target);
        } else {
          widget.onExitUp();
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(widget.entryFocus);
  }

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(_editButton);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  void _setSelection(Set<String> ids) => setState(() => _selection = ids);
  void _setSource(String id) => setState(() => _source = id);
  void _setStatus(FollowStatus status) => setState(() => _status = status);

  void _open(FollowEntry entry) {
    if (entry.hasUpdates) {
      saveSetting(
        context,
        () => widget.store.markUpdatesReadBatch(entry.followedIds),
      );
    }
    openPage<void>(
      context,
      (_) => DetailPage(
        store: widget.store,
        drama: entry.displayDrama,
        autoplay: entry.displayDrama.opensDirectPlay,
        directPlay: entry.displayDrama.opensDirectPlay,
      ),
    );
  }

  Future<void> _unfollow(List<FollowEntry> selected) async {
    final ids = {for (final entry in selected) ...entry.followedIds};
    if (ids.isEmpty) return;
    final hasSeries = ids.length > selected.length;
    final title = !hasSeries
        ? tr('取消追剧 {0} 部？', [ids.length])
        : selected.length == 1
        ? tr('取消追剧该系列（共 {0} 季）？', [ids.length])
        : tr('取消追剧 {0} 项（共 {1} 季）？', [selected.length, ids.length]);
    final content = hasSeries ? tr('将取消所选系列中全部已追季，观看记录会保留。') : tr('观看记录会保留。');

    final epoch = widget.store.profileEpoch;
    final confirmed = await showCineConfirm(
      context,
      title: title,
      message: content,
      action: tr('取消追剧'),
      danger: true,
    );
    if (!confirmed || !mounted || widget.store.profileEpoch != epoch) return;
    final saved = await saveSetting(
      context,
      () => widget.store.removeFavorites(ids),
    );
    if (!mounted || !saved || widget.store.profileEpoch != epoch) return;
    if (widget.store.favorites.isEmpty) _query.clear();
    setState(() => _selection = null);
    _keepFocus(widget.entryFocus);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.appearanceListenable,
      widget.store.sessionListenable,
      widget.store.historyListenable,
      widget.store.followListenable,
      widget.store.sourceListenable,
      widget.store.preferencesListenable,
      _query,
    ]),
    builder: (context, _) {
      final follows = widget.store.favorites;
      final sources = followedSources(follows);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final entries = groupFollowedDramas(
        follows,
        stateOf: widget.store.following,
        watchOf: widget.store.watched,
      );
      final matches = matchingFollows(
        entries,
        source: source,
        query: _query.text,
      ).toList();
      final shown = matches.where(_status.matches).toList();
      _selection = _selection?.intersection({
        for (final entry in shown) entry.key,
      });
      final view = (
        follows: follows,
        sources: sources,
        source: source,
        updateCount: matches.where(FollowStatus.updated.matches).length,
        shown: shown,
        selection: _selection,
      );
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _finishEditing();
        },
        child: AppScope.formFactorOf(context) == FormFactor.television
            ? _television(context, view)
            : _collection(context, view),
      );
    },
  );

  Set<String> _ids(_View view) => {for (final entry in view.shown) entry.key};

  Widget _collection(BuildContext context, _View view) {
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
                      : () => _setSelection(all ? {} : ids),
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
          final grid = CineLibraryPoster.gridDelegate(context, width);
          Widget block(Widget child, {double top = 0, double bottom = 8}) =>
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, top, inset, bottom),
                  child: child,
                ),
              );
          return CineCollectionScroll(
            primary: true,
            top: top,
            bottom: bottom,
            slivers: [
              if (view.sources.length >= 2)
                block(
                  CineSourcePills(
                    sources: view.sources,
                    selected: view.source,
                    onSelect: _setSource,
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
                          onPressed: () => _setStatus(status),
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
                  if (highlighted || updated.isNotEmpty)
                    block(
                      highlighted
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  CineRadius.radiusCard,
                                ),
                                gradient: LinearGradient(
                                  colors: [
                                    Color.alphaBlend(
                                      colors.primary.withValues(alpha: .16),
                                      design.surfaceCard,
                                    ),
                                    colors.primary.withValues(alpha: .02),
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: CineSectionHeader(
                                  title: label,
                                  count: entries.length,
                                ),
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
                      gridDelegate: grid,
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

  Widget _search({FocusNode? focusNode}) => SearchField(
    hint: tr('搜索追剧'),
    controller: _query,
    focusNode: focusNode,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async {
      final entries = groupFollowedDramas(
        widget.store.favorites,
        stateOf: widget.store.following,
        watchOf: widget.store.watched,
      );
      return {
        for (final entry in entries)
          if (matchesFollowEntry(entry, query)) entry.displayDrama.title,
      }.toList();
    },
  );

  Widget _textButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    FocusNode? focusNode,
  }) => FocusRing(
    radius: 20,
    child: icon == null
        ? TextButton(
            focusNode: focusNode,
            onPressed: onPressed,
            child: Text(label),
          )
        : TextButton.icon(
            focusNode: focusNode,
            onPressed: onPressed,
            icon: Icon(icon, size: CineIconSize.md),
            label: Text(label),
          ),
  );

  Widget _editButtonFor(_View view) => _textButton(
    tr('编辑'),
    view.shown.isEmpty ? null : _startEditing,
    icon: Icons.check_box_outlined,
    focusNode: _editButton,
  );

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = all.isNotEmpty && view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      all.isEmpty
          ? null
          : () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _unfollowButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    final selected = [
      for (final entry in view.shown)
        if (selection.contains(entry.key)) entry,
    ];
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selected.isEmpty ? null : () => _unfollow(selected),
        icon: const Icon(Icons.bookmark_remove_outlined, size: CineIconSize.md),
        label: Text(tr('取消追剧')),
      ),
    );
  }

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _unfollowButton(view),
    _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(String text, double size) => Semantics(
    header: true,
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
    ),
  );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('follow-source-$id'),
      label: Text(label),
      showCheckmark: false,
      selected: view.source == id,
      onSelected: (_) {
        if (view.source != id) unawaited(HapticFeedback.selectionClick());
        setState(() => _source = id);
      },
    ),
  );

  Widget? _sources(_View view, {required double inset}) {
    if (view.sources.length < 2) return null;
    final chips = [
      _sourceChip('', tr('全部'), view),
      for (final site in view.sources) _sourceChip(site.id, site.name, view),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _statusBar(_View view, double inset) => FilterPills<FollowStatus>(
    groupLabel: tr('追剧状态'),
    values: FollowStatus.values,
    selected: _status,
    padding: EdgeInsets.fromLTRB(inset, 0, inset, 4),
    labelOf: (status) => switch (status) {
      FollowStatus.all => tr('全部'),
      FollowStatus.updated => tr('有更新 ({0})', [view.updateCount]),
      FollowStatus.unfinished => tr('未看完'),
      FollowStatus.finished => tr('已看完'),
    },
    onSelect: (status) => setState(() => _status = status),
  );

  Widget _television(BuildContext context, _View view) => Focus(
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
      if (moved != true) widget.onExitUp();
      return KeyEventResult.handled;
    },
    child: Scaffold(
      body: SafeArea(
        top: false,
        child: _content(
          context,
          view,
          inset: televisionInset,
          top: 14,
          header: [
            if (view.follows.isNotEmpty || view.selection != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  8,
                ),
                child: SizedBox(
                  height: 48,
                  child: FadeSwitcher(
                    child: Row(
                      key: ValueKey(view.selection == null),
                      spacing: 12,
                      children: view.selection == null
                          ? [
                              SizedBox(
                                width: 260,
                                child: _search(
                                  focusNode: view.shown.isEmpty
                                      ? widget.entryFocus
                                      : null,
                                ),
                              ),
                              const Spacer(),
                              _editButtonFor(view),
                            ]
                          : [
                              Expanded(
                                child: _title(
                                  tr('已选择 {0} 部', [view.selection!.length]),
                                  24,
                                ),
                              ),
                              ..._editActions(view),
                            ],
                    ),
                  ),
                ),
              ),
            ?_sources(view, inset: televisionInset),
          ],
        ),
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final gridInset = inset;
      final width = constraints.maxWidth - gridInset * 2;
      const columns = 6;
      const gap = 20.0;
      const runGap = 24.0;
      final tile = (width - gap * (columns - 1)) / columns;
      final updated = [
        for (final entry in view.shown)
          if (entry.hasUpdates) entry,
      ];
      final rest = [
        for (final entry in view.shown)
          if (!entry.hasUpdates) entry,
      ];
      final sections = <(String?, List<FollowEntry>)>[
        if (updated.isNotEmpty) (tr('有更新'), updated),
        if (rest.isNotEmpty) (updated.isEmpty ? null : tr('其他追剧'), rest),
      ];
      final first = view.shown.isEmpty
          ? null
          : (updated.firstOrNull ?? rest.first);
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(
              children: [
                ...header,
                if (view.follows.isNotEmpty) _statusBar(view, inset),
              ],
            ),
          ),
          if (view.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FadeSwitcher(
                scale: true,
                child: StatusView(
                  key: ValueKey(view.follows.isEmpty),
                  title: view.follows.isEmpty ? tr('还没有追剧') : tr('没有匹配的追剧'),
                  message: view.follows.isEmpty
                      ? missingSourceHint(
                              widget.store.missingSourceRecords().follows,
                              tr('部追剧'),
                            ) ??
                            (widget.store.canBrowse
                                ? null
                                : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
                      : null,
                  icon: view.follows.isEmpty
                      ? Icons.bookmark_border_rounded
                      : Icons.search_off_rounded,
                ),
              ),
            )
          else ...[
            for (final (label, dramas) in sections) ...[
              if (label != null)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    gridInset + 4,
                    12,
                    gridInset,
                    10,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Semantics(
                      header: true,
                      child: Text.rich(
                        TextSpan(
                          text: label,
                          children: [
                            TextSpan(
                              text: '  ${dramas.length}',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  gridInset,
                  label == null ? 12 : 0,
                  gridInset,
                  0,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: runGap,
                    mainAxisExtent: ProgressPoster.extentFor(context, tile),
                  ),
                  itemCount: dramas.length,
                  itemBuilder: (context, index) {
                    final entry = dramas[index];
                    return Focus(
                      key: ValueKey((entry.key, _status)),
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) =>
                          wrapGridRow(index, columns, dramas.length, event),
                      child: EnterOnce(
                        id: (entry.key, _status),
                        played: _entered,
                        index: index,
                        child: _poster(
                          context,
                          entry,
                          tile,
                          view.selection,
                          focusNode: entry == first ? widget.entryFocus : null,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            const SliverPadding(padding: EdgeInsets.only(bottom: 27)),
          ],
        ],
      );
    },
  );

  Widget _poster(
    BuildContext context,
    FollowEntry entry,
    double width,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.displayDrama;
    final watch = widget.store.watched(drama.id);
    final total = drama.episodes;
    final String caption;
    if (watch == null) {
      caption = total > 0 ? tr('未观看 · 共 {0} 集', [total]) : tr('未观看');
    } else if (entry.finished) {
      caption = tr('已看完');
    } else {
      final long = tr('看到第 {0} 集 / 共 {1} 集', [watch.episode, total]);
      caption = total > 0 && _fits(context, long, width)
          ? long
          : tr('看到第 {0} 集', [watch.episode]);
    }
    final cornerBadge = entry.isSeries
        ? (
            entry.watchingSeason != null
                ? tr('在看第{0}季', [entry.watchingSeason!])
                : tr('未观看'),
            tr('共{0}季', [entry.seasonCount]),
          )
        : null;
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: watch != null && total > 0 ? watch.episode / total : 0,
      caption: caption,
      tag: SourceSite.byId(drama.source).name,
      badge: entry.updateBadge,
      cornerBadge: cornerBadge,
      selected: selection?.contains(entry.key),
      onTap: selection == null ? () => _open(entry) : () => _toggle(entry.key),
      onMore: selection == null
          ? () => setState(() => _selection = {entry.key})
          : null,
    );
  }

  bool _fits(BuildContext context, String text, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.copyWith(
          fontSize: AppScope.of(context).television ? 13 : 12,
          height: 1.3,
        ),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final fits = painter.width <= width - 4;
    painter.dispose();
    return fits;
  }
}
