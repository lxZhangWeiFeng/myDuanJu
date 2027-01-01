import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_library_poster.dart';
import '../components/cine_pressable.dart';
import '../components/cine_poster_card.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<WatchEntry> history,
  List<SourceSite> sources,
  String source,
  List<WatchEntry> shown,
  Set<String>? selection,
});

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.store, this.root = false});
  final LocalStore store;
  final bool root;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final _query = TextEditingController();
  final _firstPoster = FocusNode();
  final _editButton = FocusNode();
  final _searchField = FocusNode();
  final _entered = <Object>{};
  var _source = '';
  Set<String>? _selection;

  @override
  void initState() {
    super.initState();
    if (!widget.root) _keepFocus(_firstPoster);
  }

  @override
  void dispose() {
    _query.dispose();
    _firstPoster.dispose();
    _editButton.dispose();
    _searchField.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target, [FocusNode? fallback]) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        for (final node in [target, ?fallback]) {
          if (node.context?.mounted ?? false) {
            revealFocus(node);
            return;
          }
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(_firstPoster);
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

  Future<void> _remove(Set<String> ids, {required bool clear}) async {
    if (ids.isEmpty) return;

    final title = clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length]);
    final message = clear
        ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
        : tr('追剧不受影响。');
    final epoch = widget.store.profileEpoch;
    final confirmed = await showCineConfirm(
      context,
      title: title,
      message: message,
      action: clear ? tr('清空') : tr('删除'),
      danger: true,
    );
    if (!confirmed || !mounted || widget.store.profileEpoch != epoch) return;
    final saved = await saveSetting(
      context,
      () => widget.store.removeHistory(ids),
    );
    if (!mounted || !saved || widget.store.profileEpoch != epoch) return;
    if (widget.store.history.isEmpty) _query.clear();
    setState(() => _selection = null);
    _keepFocus(_firstPoster, _searchField);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.appearanceListenable,
      widget.store.sessionListenable,
      widget.store.historyListenable,
      widget.store.sourceListenable,
      widget.store.preferencesListenable,
      _query,
    ]),
    builder: (context, _) {
      final history = widget.store.history;
      final sources = watchedSources(history);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final shown = [
        for (final entry in history)
          if ((source.isEmpty || entry.drama.source == source) &&
              matchesWatchTitle(entry, _query.text))
            entry,
      ];
      _selection = _selection?.intersection({
        for (final entry in shown) entry.drama.id,
      });
      final view = (
        history: history,
        sources: sources,
        source: source,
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

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _collection(BuildContext context, _View view) {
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
                      : () => _setSelection(all ? {} : ids),
                ),
                if (selection.isNotEmpty && !all)
                  CineFilterPill(
                    label: tr('反选'),
                    onPressed: () => _setSelection(ids.difference(selection)),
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
          final availableWidth = box.maxWidth - inset * 2;
          final columns = isCompactUi(context)
              ? 1
              : ((availableWidth + 12) / (340 + 12)).floor().clamp(1, 3);
          final design = AppDesign.of(context);
          double line(TextStyle style) =>
              CinePosterTextLine.heightOf(context, style);
          final cardHeight =
              56 +
              2 * line(design.cardTitle) +
              line(design.micro) +
              line(design.meta);
          Widget block(Widget child) => SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
              child: child,
            ),
          );
          Widget card(WatchEntry entry) {
            final id = entry.drama.id;
            return _HistoryPosterCard(
              key: ValueKey(id),
              entry: entry,
              selected: selection?.contains(id),
              onLongPress: selection == null ? () => _toggle(id) : null,
              onTap: selection != null
                  ? () => _toggle(id)
                  : () => openPage<void>(
                      context,
                      (_) => DetailPage(
                        store: widget.store,
                        drama: entry.drama,
                        autoplay: entry.drama.opensDirectPlay,
                        directPlay: entry.drama.opensDirectPlay,
                      ),
                    ),
            );
          }

          return CineCollectionScroll(
            primary: true,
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
                    onSelect: _setSource,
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
                  sliver: columns > 1
                      ? SliverGrid.builder(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                crossAxisSpacing: 12,
                                mainAxisSpacing: 12,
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

  Widget _search({FocusNode? focusNode}) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async => {
      for (final entry in widget.store.history)
        if (matchesWatchTitle(entry, query)) entry.drama.title,
    }.toList(),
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

  List<Widget> _browseActions(_View view) => [
    _textButton(
      tr('编辑'),
      view.shown.isEmpty ? null : _startEditing,
      icon: Icons.check_box_outlined,
      focusNode: _editButton,
    ),
    _textButton(
      tr('清空'),
      view.shown.isEmpty ? null : () => _remove(_ids(view), clear: true),
      icon: Icons.delete_outline_rounded,
    ),
  ];

  Widget _selectAll(_View view) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      radius: 20,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty
            ? null
            : () => _remove(selection, clear: false),
        icon: const Icon(Icons.delete_outline_rounded, size: CineIconSize.md),
        label: Text(tr('删除')),
      ),
    );
  }

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _deleteButton(view),
    _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(_View view, double size) => Semantics(
    header: true,
    child: FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: ValueKey(view.selection == null),
        view.selection == null
            ? tr('观看记录')
            : tr('已选择 {0} 部', [view.selection!.length]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: size, fontWeight: FontWeight.w800),
      ),
    ),
  );

  Widget _trailing(_View view, Widget search, {double spacing = 8}) =>
      FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerEnd,
        child: Row(
          key: ValueKey(view.selection == null),
          mainAxisSize: MainAxisSize.min,
          spacing: spacing,
          children: view.selection == null
              ? [search, ..._browseActions(view)]
              : _editActions(view),
        ),
      );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('history-source-$id'),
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

  Widget _television(BuildContext context, _View view) => Scaffold(
    body: SafeArea(
      child: _content(
        context,
        view,
        inset: televisionInset,
        top: 27,
        header: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              televisionInset,
              0,
              televisionInset,
              8,
            ),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 12,
                children: [
                  Expanded(child: _title(view, 24)),
                  _trailing(
                    view,
                    SizedBox(
                      width: 260,
                      child: _search(focusNode: _searchField),
                    ),
                    spacing: 12,
                  ),
                ],
              ),
            ),
          ),
          ?_sources(view, inset: televisionInset),
        ],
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
      final width = constraints.maxWidth - inset * 2;
      const columns = 6;
      const gap = 20.0;
      const runGap = 24.0;
      final tile = (width - gap * (columns - 1)) / columns;
      final entries = view.shown;
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(children: header),
          ),
          if (view.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FadeSwitcher(
                scale: true,
                child: StatusView(
                  key: ValueKey(view.history.isEmpty),
                  title: view.history.isEmpty ? tr('还没有观看记录') : tr('没有匹配的记录'),
                  message: view.history.isEmpty
                      ? missingSourceHint(
                          widget.store.missingSourceRecords().history,
                          tr('条观看记录'),
                        )
                      : null,
                  icon: view.history.isEmpty
                      ? Icons.history_rounded
                      : Icons.search_off_rounded,
                ),
              ),
            )
          else ...[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: runGap,
                  mainAxisExtent: ProgressPoster.extentFor(context, tile),
                ),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  return Focus(
                    key: ValueKey(entry.drama.id),
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) =>
                        wrapGridRow(index, columns, entries.length, event),
                    child: EnterOnce(
                      id: entry.drama.id,
                      played: _entered,
                      index: index,
                      child: _poster(
                        context,
                        entry,
                        tile,
                        view.selection,
                        focusNode: index == 0 ? _firstPoster : null,
                      ),
                    ),
                  );
                },
              ),
            ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 27)),
          ],
        ],
      );
    },
  );

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    double width,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    final long = tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total]);
    return ProgressPoster(
      drama: drama,
      width: width,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: total > 0 && entry.episode >= total && entry.finished
          ? tr('已看完')
          : total > 0 && _fits(context, long, width)
          ? long
          : tr('看到第 {0} 集', [entry.episode]),
      tag: SourceSite.byId(drama.source).name,
      selected: selection?.contains(drama.id),
      onTap: selection == null
          ? () => openPage<void>(
              context,
              (_) => DetailPage(
                store: widget.store,
                drama: drama,
                autoplay: drama.opensDirectPlay,
                directPlay: drama.opensDirectPlay,
              ),
            )
          : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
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

class _HistoryPosterCard extends StatelessWidget {
  const _HistoryPosterCard({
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
    final design = AppDesign.of(context);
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
              child: CinePosterFrame(
                borderRadius: BorderRadius.circular(10),
                child: DramaCover(
                  drama: entry.drama,
                  radius: 0,
                  details: false,
                  adaptiveDecode: true,
                ),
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
