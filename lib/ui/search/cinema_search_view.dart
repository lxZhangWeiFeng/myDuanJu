import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../search_clipboard.dart';
import '../../source_health.dart';
import '../app_scope.dart' show desktopPlatform;
import '../search/aggregate_results.dart';
import '../theme/app_design.dart';
import '../widgets/drama_grid.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_drama_sliver.dart';
import '../components/cine_pressable.dart';
import '../components/cine_poster_card.dart';
import '../shell/shell_metrics.dart';

class CinemaSearchView<T> extends StatefulWidget {
  const CinemaSearchView({
    super.key,
    required this.store,
    required this.source,
    required this.controller,
    required this.focus,
    required this.hint,
    required this.autofocus,
    required this.available,
    required this.scopes,
    required this.scope,
    required this.protectedScope,
    required this.submitted,
    required this.clipboard,
    required this.suggestionsPending,
    required this.suggestions,
    required this.results,
    required this.aggregate,
    required this.resultSource,
    required this.grouped,
    required this.onPresentation,
    required this.groupsFor,
    required this.health,
    required this.onLoadMore,
    required this.onScope,
    required this.onChanged,
    required this.onSubmit,
    required this.onFill,
    required this.onForget,
    required this.onClearRecent,
    required this.onDismissClipboard,
    required this.onRetryFailed,
    required this.onFilter,
    required this.onOpen,
    required this.onMore,
  });

  final LocalStore store;
  final SourceSite source;
  final TextEditingController controller;
  final FocusNode focus;
  final String hint;
  final bool autofocus;
  final bool available;
  final List<CineSegment<T>> scopes;
  final T scope;
  final bool protectedScope;
  final String submitted;
  final String? clipboard;
  final bool suggestionsPending;
  final List<String> suggestions;
  final DramaFeed? results;
  final AggregateSearchProgress? aggregate;
  final String resultSource;
  final bool grouped;
  final ValueChanged<bool> onPresentation;
  final List<AggregateDramaGroup> Function(AggregateSearchProgress) groupsFor;
  final SourceHealthRegistry health;
  final Future<void> Function() onLoadMore;
  final ValueChanged<T> onScope;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmit;
  final ValueChanged<String> onFill;
  final ValueChanged<String> onForget;
  final VoidCallback onClearRecent;
  final VoidCallback onDismissClipboard;
  final VoidCallback onRetryFailed;
  final ValueChanged<String> onFilter;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama> onMore;

  @override
  State<CinemaSearchView<T>> createState() => _CinemaSearchViewState<T>();
}

class _CinemaSearchViewState<T> extends State<CinemaSearchView<T>> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _glassOffset = ValueNotifier<double>(0);
  late String _query;
  bool _resetPending = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateGlass);
    _query = widget.controller.text.trim();
    widget.controller.addListener(_updateQuery);
  }

  void _updateQuery() {
    final query = widget.controller.text.trim();
    if (_query == query) return;
    if (_query == widget.submitted ||
        query == widget.submitted ||
        query.isEmpty) {
      _resetScroll();
    }
    setState(() => _query = query);
  }

  void _updateGlass() {
    if (_resetPending || _scroll.positions.length != 1) return;
    final offset = _scroll.offset.clamp(0.0, 36.0);
    if (_glassOffset.value != offset) _glassOffset.value = offset;
  }

  void _resetScroll() {
    _glassOffset.value = 0;
    if (_resetPending) return;
    _resetPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _resetPending = false;
      if (_scroll.positions.length != 1) return;
      final position = _scroll.position;
      if (position.hasPixels &&
          (position.pixels != 0 || position.isScrollingNotifier.value)) {
        position.jumpTo(0);
      }
    });
  }

  @override
  void didUpdateWidget(covariant CinemaSearchView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_updateQuery);
      widget.controller.addListener(_updateQuery);
      _query = widget.controller.text.trim();
    }
    if (oldWidget.scope != widget.scope ||
        oldWidget.submitted != widget.submitted ||
        oldWidget.results != widget.results ||
        oldWidget.resultSource != widget.resultSource ||
        oldWidget.grouped != widget.grouped ||
        oldWidget.suggestions.isNotEmpty != widget.suggestions.isNotEmpty) {
      _resetScroll();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_updateQuery);
    _scroll.dispose();
    _glassOffset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final design = AppDesign.of(context);
      final inset = cinePageInset(context);
      final wide = AppBreakpoints.isWide(constraints.maxWidth);
      final centeredInset = math.max(
        inset,
        (constraints.maxWidth - AppLayoutWidth.wideGrid) / 2,
      );
      final bottom = ShellMetrics.bottomClearanceOf(context);
      final toolbar = CineSearchInput.heightOf(context);
      final top = MediaQuery.paddingOf(context).top + toolbar;
      final title = widget.available
          ? CineSearchInput(
              controller: widget.controller,
              focusNode: widget.focus,
              autofocus: widget.autofocus,
              hint: widget.hint,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmit,
            )
          : Semantics(header: true, child: Text(tr('搜索')));
      final back = CineRoundAction(
        icon: Icons.arrow_back_rounded,
        label: MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: () => Navigator.maybePop(context),
      );
      return Scaffold(
        backgroundColor: design.canvas,
        body: Stack(
          fit: StackFit.expand,
          children: [
            SafeArea(
              top: false,
              bottom: false,
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  widget.store.appearanceListenable,
                  widget.store.sessionListenable,
                  widget.store.searchListenable,
                  widget.store.historyListenable,
                  widget.store.layoutListenable,
                  widget.store.preferencesListenable,
                  widget.health,
                ]),
                builder: (context, _) {
                  final query = _query;
                  final editing = query != widget.submitted;
                  final feed = editing ? null : widget.results;
                  final aggregate = editing ? null : widget.aggregate;
                  final clipboard = widget.available
                      ? clipboardSearchQuery(
                          widget.clipboard,
                          current: query,
                          submitted: widget.submitted,
                        )
                      : null;
                  final scroll = CineShimmerScope(
                    animate:
                        (feed != null && feed.loading && feed.items.isEmpty) ||
                        (aggregate != null &&
                            !aggregate.complete &&
                            aggregate.totalResults == 0),
                    child: CustomScrollView(
                      controller: _scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(child: SizedBox(height: top + 8)),
                        if (widget.available && widget.scopes.length > 1)
                          _block(
                            centeredInset,
                            wide
                                ? Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 480,
                                      ),
                                      child: CineSegmentedControl<T>(
                                        segments: widget.scopes,
                                        value: widget.scope,
                                        semanticLabel: tr('搜索范围'),
                                        onChanged: widget.onScope,
                                      ),
                                    ),
                                  )
                                : CineSegmentedControl<T>(
                                    segments: widget.scopes,
                                    value: widget.scope,
                                    semanticLabel: tr('搜索范围'),
                                    onChanged: widget.onScope,
                                  ),
                          ),
                        if (widget.available && widget.protectedScope)
                          _block(
                            centeredInset,
                            CineNotice(
                              message: tr('当前仅搜索非限制级站源'),
                              icon: Icons.shield_outlined,
                            ),
                          ),
                        if (clipboard != null)
                          _block(
                            centeredInset,
                            _ClipboardSuggestion(
                              query: clipboard,
                              onSearch: () => widget.onSubmit(clipboard),
                              onDismiss: widget.onDismissClipboard,
                            ),
                          ),
                        if (!widget.available)
                          _empty(
                            centeredInset,
                            CineEmptyState(
                              icon: Icons.search_off_rounded,
                              title: widget.store.canBrowse
                                  ? tr('当前用户没有此站源权限')
                                  : tr('当前用户没有此操作权限'),
                              description: tr('请返回剧库后重新选择。'),
                            ),
                          )
                        else if (editing && widget.suggestions.isNotEmpty)
                          _block(centeredInset, _suggestions(query))
                        else if (aggregate != null)
                          ..._aggregateSlivers(aggregate, centeredInset)
                        else if (feed != null)
                          ..._resultSlivers(feed, centeredInset)
                        else
                          ..._inputSlivers(
                            centeredInset,
                            query: query,
                            hasClipboard: clipboard != null,
                          ),
                        SliverToBoxAdapter(child: SizedBox(height: bottom)),
                      ],
                    ),
                  );
                  return AutoLoadMore(
                    feed: feed,
                    child: AggregatePaging(
                      progress: aggregate,
                      loadMore: widget.onLoadMore,
                      child: scroll,
                    ),
                  );
                },
              ),
            ),
            PositionedDirectional(
              top: 0,
              start: 0,
              end: 0,
              child: CineGlassAppBar(
                leading: back,
                title: title,
                scrollOffsetListenable: _glassOffset,
                tierOverride: cinePageGlassTier(context),
                toolbarHeight: toolbar,
                horizontalPadding: centeredInset,
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _block(double inset, Widget child) => SliverPadding(
    padding: EdgeInsets.fromLTRB(inset, 0, inset, CineSpace.spaceSM),
    sliver: SliverToBoxAdapter(child: child),
  );

  Widget _empty(double inset, Widget child) => _block(
    inset,
    Padding(
      padding: const EdgeInsets.symmetric(vertical: CineSpace.spaceSM),
      child: child,
    ),
  );

  Widget _suggestions(String query) => CineGroupedCard(
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, word) in widget.suggestions.indexed) ...[
          if (index != 0) const Divider(height: 1, indent: 12, endIndent: 12),
          _SearchSuggestion(
            word: word,
            query: query,
            onSearch: () => widget.onSubmit(word),
            onFill: () => widget.onFill(word),
          ),
        ],
      ],
    ),
  );

  Widget _searchProgress(double inset, String message) => _empty(
    inset,
    Semantics(
      liveRegion: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: CineSpace.spaceSM,
        children: [
          const ExcludeSemantics(
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          Flexible(
            child: Text(message, style: AppDesign.of(context).cardTitle),
          ),
        ],
      ),
    ),
  );

  List<Widget> _inputSlivers(
    double inset, {
    required String query,
    required bool hasClipboard,
  }) {
    final incognito = widget.store.isIncognito(widget.source.id);
    final searches = widget.store.recentSearches;
    return [
      if (incognito)
        _block(
          inset,
          CineNotice(
            message: tr('无痕浏览：不记录本次搜索'),
            icon: Icons.visibility_off_outlined,
          ),
        ),
      if (widget.suggestionsPending)
        _searchProgress(inset, tr('正在获取搜索建议…'))
      else if (query.isNotEmpty)
        _block(
          inset,
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CineFilterPill(
              label: tr('搜索「{0}」', [query]),
              icon: Icons.search_rounded,
              onPressed: () => widget.onSubmit(query),
            ),
          ),
        )
      else if (searches.isNotEmpty)
        _block(
          inset,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              CineSectionHeader(
                title: tr('最近搜索'),
                actionLabel: tr('清空'),
                actionIcon: Icons.delete_outline_rounded,
                onAction: widget.onClearRecent,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final term in searches)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: CineFilterPill(
                            label: term,
                            icon: Icons.history_rounded,
                            semanticHint: tr('长按删除记录'),
                            onPressed: () => widget.onSubmit(term),
                            onLongPress: () => widget.onForget(term),
                          ),
                        ),
                        if (desktopPlatform)
                          IconButton(
                            tooltip: '${tr('删除记录')} · $term',
                            icon: const Icon(
                              Icons.close_rounded,
                              size: CineIconSize.sm,
                            ),
                            onPressed: () => widget.onForget(term),
                          ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        )
      else if (!hasClipboard)
        _empty(
          inset,
          CineEmptyState(
            icon: Icons.search_rounded,
            title: tr('搜索'),
            description: tr('输入剧名或关键词'),
          ),
        ),
    ];
  }

  List<Widget> _resultSlivers(DramaFeed feed, double inset) => [
    if (feed.items.isEmpty && !feed.loading)
      _empty(
        inset,
        _emptyResult(
          failed: feed.error.isNotEmpty,
          message: feed.error.isNotEmpty ? feed.error : null,
          onRetry: feed.error.isNotEmpty
              ? () => feed.reload(force: true)
              : null,
        ),
      )
    else ...[
      if (feed.loading && feed.items.isEmpty)
        _searchProgress(inset, tr('正在搜索')),
      if (feed.warning.isNotEmpty)
        _block(
          inset,
          CineNotice(
            message: feed.warning,
            warning: true,
            icon: Icons.warning_amber_rounded,
          ),
        ),
      _grid(
        inset,
        items: feed.items,
        loading: feed.loading && feed.items.isEmpty,
        sourceId: widget.source.id,
      ),
      if (feed.items.isNotEmpty) _block(inset, CineFeedFooter(feed: feed)),
    ],
  ];

  List<Widget> _aggregateSlivers(
    AggregateSearchProgress progress,
    double inset,
  ) {
    final sources = progress.matches;
    final current = !widget.grouped && sources.containsKey(widget.resultSource)
        ? widget.resultSource
        : '';
    final items = progress.resultsFor(current);
    late final filters = [
      CineFilterPill(
        label: tr('{0}（{1}）', [tr('全部'), progress.totalResults]),
        selected: current.isEmpty,
        onPressed: () => widget.onFilter(''),
      ),
      for (final source in sources.entries)
        CineFilterPill(
          label: tr('{0}（{1}）', [
            SourceSite.byId(source.key).name,
            source.value.length,
          ]),
          selected: source.key == current,
          onPressed: () => widget.onFilter(source.key),
        ),
    ];
    return [
      _block(
        inset,
        _AggregateProgress(progress: progress, onRetry: widget.onRetryFailed),
      ),
      _block(
        inset,
        AggregatePresentationToggle(
          grouped: widget.grouped,
          onChanged: widget.onPresentation,
        ),
      ),
      if (!widget.grouped && (sources.length > 1 || current.isNotEmpty))
        _block(
          inset,
          desktopPlatform
              ? Wrap(spacing: 8, runSpacing: 4, children: filters)
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(spacing: 8, children: filters),
                ),
        ),
      if (items.isNotEmpty && widget.grouped)
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: AggregateGroupSliver(
            groups: widget.groupsFor(progress),
            onOpen: widget.onOpen,
          ),
        )
      else if (items.isNotEmpty || !progress.complete)
        _grid(
          inset,
          items: items,
          loading: items.isEmpty,
          labelSources: progress.totalSources > 1,
          sourceId: current.isEmpty ? null : current,
        )
      else
        _empty(
          inset,
          _emptyResult(
            failed: progress.failedSources > 0,
            onRetry: progress.failedSources > 0 ? widget.onRetryFailed : null,
          ),
        ),
      _block(
        inset,
        AggregateMoreButton(
          progress: progress,
          loadMore: widget.onLoadMore,
          retry: widget.onRetryFailed,
        ),
      ),
    ];
  }

  Widget _grid(
    double inset, {
    required List<Drama> items,
    required bool loading,
    String? sourceId,
    bool labelSources = false,
  }) => SliverPadding(
    padding: EdgeInsets.symmetric(horizontal: inset),
    sliver: CineDramaSliver(
      store: widget.store,
      items: items,
      onOpen: widget.onOpen,
      onMore: widget.onMore,
      sourceId: sourceId,
      labelSources: labelSources,
      loading: loading,
      gridOnly: true,
    ),
  );

  Widget _emptyResult({
    required bool failed,
    String? message,
    VoidCallback? onRetry,
  }) => CineEmptyState(
    icon: failed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
    title: failed ? tr('搜索失败') : tr('没有找到「{0}」', [widget.submitted]),
    description: message ?? (failed ? tr('暂时无法加载') : tr('换个关键词试试')),
    primaryAction: onRetry == null
        ? null
        : CineEmptyAction(
            label: tr('重试'),
            onPressed: onRetry,
            icon: Icons.refresh_rounded,
          ),
  );
}

class _ClipboardSuggestion extends StatelessWidget {
  const _ClipboardSuggestion({
    required this.query,
    required this.onSearch,
    required this.onDismiss,
  });

  final String query;
  final VoidCallback onSearch;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final label = tr('粘贴并搜索：「{0}」', [query]);
    return CineGroupedCard(
      color: colors.primaryContainer,
      padding: const EdgeInsetsDirectional.fromSTEB(4, 2, 4, 2),
      child: Row(
        children: [
          Expanded(
            child: CinePressable(
              expand: true,
              semanticLabel: label,
              onTap: onSearch,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(
                      Icons.content_paste_go_rounded,
                      color: colors.onPrimaryContainer,
                      size: CineIconSize.regular,
                    ),
                    Expanded(
                      child: Text(
                        label,
                        style: design.cardTitle.copyWith(
                          color: colors.onPrimaryContainer,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          CineRoundAction(
            icon: Icons.close_rounded,
            label: tr('关闭剪贴板提示'),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

class _SearchSuggestion extends StatelessWidget {
  const _SearchSuggestion({
    required this.word,
    required this.query,
    required this.onSearch,
    required this.onFill,
  });

  final String word;
  final String query;
  final VoidCallback onSearch;
  final VoidCallback onFill;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final match = RegExp(
      RegExp.escape(query),
      caseSensitive: false,
    ).firstMatch(word);
    final label = match == null
        ? Text(
            word,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: design.cardTitle,
          )
        : Text.rich(
            TextSpan(
              children: [
                TextSpan(text: word.substring(0, match.start)),
                TextSpan(
                  text: word.substring(match.start, match.end),
                  style: TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                TextSpan(text: word.substring(match.end)),
              ],
            ),
            style: design.cardTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          );
    return Row(
      children: [
        Expanded(
          child: CinePressable(
            expand: true,
            onTap: onSearch,
            semanticLabel: word,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                spacing: 10,
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: 19,
                    color: design.textSecondary,
                  ),
                  Expanded(child: label),
                ],
              ),
            ),
          ),
        ),
        CineRoundAction(
          icon: Icons.north_west_rounded,
          label: tr('填入搜索框'),
          onPressed: onFill,
          haptic: CineHaptic.selection,
        ),
      ],
    );
  }
}

class _AggregateProgress extends StatelessWidget {
  const _AggregateProgress({required this.progress, required this.onRetry});

  final AggregateSearchProgress progress;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final failed = progress.failedSources;
    final status = progress.complete
        ? tr('在 {0} 个站源中找到 {1} 个结果', [
            progress.matches.length,
            progress.totalResults,
          ])
        : tr('正在搜索 {0}/{1} 个站源…', [
            progress.searchedSources,
            progress.totalSources,
          ]);
    return CineGroupedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Semantics(
            liveRegion: progress.complete,
            child: Text(status, style: tabular(design.cardTitle)),
          ),
          LinearProgressIndicator(
            value: progress.totalSources == 0
                ? 1
                : progress.searchedSources / progress.totalSources,
            semanticsLabel: tr('搜索进度'),
            borderRadius: cinePillRadius,
            stopIndicatorColor: Colors.transparent,
          ),
          Text(
            tr('已完成 {0}/{1} 个站源', [
              progress.searchedSources,
              progress.totalSources,
            ]),
            style: tabular(design.meta),
          ),
          if (failed > 0)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  tr('{0} 个站源未能完成搜索', [failed]),
                  style: tabular(design.meta),
                ),
                if (progress.complete && !progress.loadingMore)
                  CineFilterPill(
                    label: tr('重试失败'),
                    icon: Icons.refresh_rounded,
                    onPressed: onRetry,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
