import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../search_clipboard.dart';
import '../../source_catalog.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../android/pages/android_search_page.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../shell/shell_metrics.dart';
import '../theme/app_design.dart';
import '../widgets/desktop_content.dart';
import '../theme/motion.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_quick_sheet.dart';
import '../widgets/filter_pills.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';
import 'aggregate_results.dart';

Future<void> showSearchDramaActions(
  BuildContext context,
  LocalStore store,
  Drama drama,
) => showDramaQuickActions(
  context,
  store,
  drama,
  onAggregateSearch: () => openAggregateSearchForDrama(context, store, drama),
);

Future<void> openAggregateSearchForDrama(
  BuildContext context,
  LocalStore store,
  Drama drama,
) => openPage<void>(
  context,
  (_) => SearchPage(
    store: store,
    source: SourceSite.byId(drama.source),
    query: drama.title,
    initialAggregate: true,
  ),
);

enum _SearchScope { current, all, pinned }

typedef _SourceAccess = ({
  int epoch,
  List<SourceSite> allowed,
  SourceSite? current,
  List<SourceSite> all,
  List<SourceSite> pinned,
});

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
    this.initialAggregate = false,
  });
  final LocalStore store;
  final SourceSite source;
  final String query;
  final bool initialAggregate;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static int _nextSearchScope = 0;
  final _searchScope = '${++_nextSearchScope}';
  late final _controller = TextEditingController(text: widget.query);
  final _focus = FocusNode();
  late AppRepository _repository;
  late _SourceAccess _access;
  var _scope = _SearchScope.current;
  int _accessRevision = 0;
  late final _aggregate = AggregateSearch(
    load: (site, query, timeout) => SourceCatalog(
      _repository,
      site,
    ).search(query, scope: _searchScope, timeout: timeout, force: true),
    loadPage: (site, query, page, timeout) =>
        SourceCatalog(_repository, site).search(
          query,
          page: page,
          scope: _searchScope,
          timeout: timeout,
          force: true,
        ),
  );
  AggregateSearchProgress? _aggregateProgress;
  String _resultSource = '';
  bool _grouped = true;

  void _selectPresentation(bool grouped) => setState(() => _grouped = grouped);

  List<AggregateDramaGroup> _groups(AggregateSearchProgress progress) =>
      groupAggregateDramas(
        progress.resultsFor(''),
        pinned: widget.store.pinnedSources,
        compareHealth: _repository.sourceHealth.compare,
      );
  DramaFeed? _results;
  String _submitted = '';
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  final _shownSuggestions = <Object>{};
  late final AppLifecycleListener _lifecycle;
  String? _clipboardQuery;
  String? _dismissedClipboard;
  bool _readingClipboard = false;
  bool _clearingRecent = false;
  bool _ready = false;
  Listenable? _storeChanges;

  void _attachStoreChanges() {
    _storeChanges = Listenable.merge([
      widget.store.sessionListenable,
      widget.store.sourceListenable,
    ])..addListener(_refreshAccess);
  }

  void _detachStoreChanges() {
    _storeChanges?.removeListener(_refreshAccess);
    _storeChanges = null;
  }

  @override
  void initState() {
    super.initState();
    _access = _readAccess();
    if (widget.initialAggregate && _scopeOptions.contains(_SearchScope.all)) {
      _scope = _SearchScope.all;
    }
    _attachStoreChanges();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (ModalRoute.isCurrentOf(context) == true) {
          unawaited(_refreshClipboard());
        }
      },
    );
    unawaited(_refreshClipboard());
  }

  Future<void> _refreshClipboard() async {
    if (_readingClipboard || !widget.store.canBrowse) return;
    final store = widget.store;
    final epoch = store.profileEpoch;
    _readingClipboard = true;
    String? query;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      query = clipboardSearchQuery(data?.text);
    } catch (_) {
    } finally {
      _readingClipboard = false;
    }
    if (mounted &&
        identical(widget.store, store) &&
        store.canBrowse &&
        store.profileEpoch == epoch &&
        query != _clipboardQuery) {
      setState(() => _clipboardQuery = query);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _repository = AppScope.of(context).repository;
    if (widget.query.trim().isNotEmpty) _submit(widget.query);
  }

  @override
  void dispose() {
    _detachStoreChanges();
    _lifecycle.dispose();
    _cancelSearch();
    _results?.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  Future<void> _confirmClearRecent() async {
    if (_clearingRecent || ModalRoute.isCurrentOf(context) != true) return;
    _clearingRecent = true;
    final store = widget.store;
    final epoch = store.profileEpoch;
    try {
      final confirmed = await showCineConfirm(
        context,
        title: tr('清空最近搜索'),
        message: tr('确定要清空所有最近搜索记录吗？'),
        action: tr('清空'),
        danger: true,
      );
      if (!confirmed ||
          !mounted ||
          widget.store != store ||
          store.profileEpoch != epoch) {
        return;
      }
      unawaited(HapticFeedback.lightImpact());
      await store.clearRecentSearches().catchError((Object _) {});
    } finally {
      _clearingRecent = false;
    }
  }

  Widget _highlightedSuggestion(
    BuildContext context,
    String text,
    String keyword,
  ) {
    if (keyword.isEmpty) return Text(text);
    final lowerText = text.toLowerCase();
    final lowerKeyword = keyword.toLowerCase();
    final start = lowerText.indexOf(lowerKeyword);
    if (start < 0) return Text(text);
    final end = start + lowerKeyword.length;
    final primary = Theme.of(context).colorScheme.primary;
    return Text.rich(
      TextSpan(
        children: [
          if (start > 0) TextSpan(text: text.substring(0, start)),
          TextSpan(
            text: text.substring(start, end),
            style: TextStyle(color: primary, fontWeight: FontWeight.w700),
          ),
          if (end < text.length) TextSpan(text: text.substring(end)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _detachStoreChanges();
      _attachStoreChanges();
    }
    if (oldWidget.store != widget.store ||
        oldWidget.source.id != widget.source.id) {
      _refreshAccess(reset: true);
    }
  }

  _SourceAccess _readAccess() {
    final store = widget.store;
    final allowed = store.canBrowse ? store.sources : const <SourceSite>[];
    final currentId = widget.source.id;
    return (
      epoch: store.profileEpoch,
      allowed: allowed,
      current: allowed.where((site) => site.id == currentId).firstOrNull,
      all: aggregateSearchSources(allowed, currentId: currentId),
      pinned: aggregateSearchSources(
        allowed,
        currentId: currentId,
        onlyPinned: store.pinnedSources,
      ),
    );
  }

  List<_SearchScope> get _scopeOptions => [
    _SearchScope.current,
    if (_access.allowed.length > 1 && _access.all.isNotEmpty) _SearchScope.all,
    if (_access.pinned.length >= 2) _SearchScope.pinned,
  ];

  List<SourceSite> get _targets => switch (_scope) {
    _SearchScope.current => [?_access.current],
    _SearchScope.all => _access.all,
    _SearchScope.pinned => _access.pinned,
  };

  bool get _protectsAdult =>
      _access.current?.adult != true &&
      _access.allowed.any((site) => site.adult);

  void _refreshAccess({bool reset = false}) {
    final previous = _access;
    final previousScope = _scope;
    final targets = _targets;
    _access = _readAccess();
    if (!_ready) return;
    if (reset || previous.epoch != _access.epoch) {
      _scope = _SearchScope.current;
      _accessRevision++;
      _clipboardQuery = null;
      _dismissedClipboard = null;
      _controller.clear();
      _focus.unfocus();
      _startSearch('');
      return;
    }
    if (!_scopeOptions.contains(_scope)) _scope = _SearchScope.current;
    if (previousScope != _scope || !listEquals(targets, _targets)) {
      _accessRevision++;
      _startSearch(_submitted);
    } else if (!listEquals(previous.allowed, _access.allowed) ||
        !listEquals(previous.pinned, _access.pinned)) {
      setState(() {});
    }
  }

  void _selectScope(_SearchScope scope) {
    if (_scope == scope || !_scopeOptions.contains(scope)) return;
    _scope = scope;
    _startSearch(_submitted);
  }

  void _submit(String text) {
    final query = text.trim();
    if (query.isEmpty || _targets.isEmpty) return;
    _controller.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _focus.unfocus();
    unawaited(
      widget.store
          .rememberSearch(query, source: widget.source.id)
          .catchError((Object _) {}),
    );
    _startSearch(query);
  }

  void _cancelSearch() {
    _debounce?.cancel();
    _debounce = null;
    _suggestion++;
    _aggregate.cancel();
    unawaited(_repository.cancelSuggestions(scope: _searchScope));
    unawaited(_repository.cancelSearch(scope: _searchScope));
  }

  void _startSearch(String query) {
    _cancelSearch();
    final previous = _results;
    final targets = _targets;
    setState(() {
      _submitted = query;
      _suggestions = const [];
      _results = null;
      _aggregateProgress = null;
      _resultSource = '';
    });
    if (previous != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
    if (query.isEmpty || targets.isEmpty) return;
    if (_scope != _SearchScope.current) {
      unawaited(
        _aggregate.start(
          query,
          targets,
          onProgress: (progress) {
            if (mounted) setState(() => _aggregateProgress = progress);
          },
        ),
      );
    } else {
      final catalog = SourceCatalog(_repository, targets.single);
      final results = _results = DramaFeed(
        load: (page, force) => catalog.search(
          query,
          page: page,
          scope: _searchScope,
          force: force,
        ),
      );
      results.addListener(() {
        if (mounted && identical(_results, results)) setState(() {});
      });
      unawaited(results.reload());
    }
  }

  SourceSite? get _suggestionSource =>
      _scope == _SearchScope.current &&
          _access.current?.searchSuggestions == true
      ? _access.current
      : null;

  void _changed(String text) {
    final query = text.trim();
    if (query.isEmpty) {
      if (_submitted.isEmpty &&
          _results == null &&
          _suggestions.isEmpty &&
          _aggregateProgress == null &&
          _debounce == null) {
        return;
      }
      _startSearch('');
      return;
    }
    _debounce?.cancel();
    _debounce = null;
    final generation = ++_suggestion;
    final source = _suggestionSource;
    if (source != null && query != _submitted) {
      _debounce = Timer(const Duration(milliseconds: 250), () async {
        List<String> items = const [];
        try {
          items = await _repository.suggestions(
            source.id,
            query,
            scope: _searchScope,
          );
        } catch (_) {}
        if (!mounted || generation != _suggestion) return;
        setState(() {
          _debounce = null;
          _suggestions = items;
        });
      });
    }
    setState(() => _suggestions = const []);
  }

  void _open(Drama drama) {
    if (!widget.store.canBrowse || !widget.store.allowsSource(drama.source)) {
      return;
    }
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: drama),
    );
  }

  String get _hint => _scope == _SearchScope.current
      ? tr('在 {0} 中搜索', [_access.current?.name ?? widget.source.name])
      : tr('聚合搜索剧名或关键词');

  double _resultInset(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.television => televisionInset,
        FormFactor.phone => 16,
        _ => 24,
      };

  Widget _scopeBar(BuildContext context) => FilterPills<_SearchScope>(
    groupLabel: tr('搜索范围'),
    padding: EdgeInsets.symmetric(horizontal: _resultInset(context)),
    values: _scopeOptions,
    selected: _scope,
    labelOf: (scope) => switch (scope) {
      _SearchScope.current => tr('当前：{0}', [
        _access.current?.name ?? widget.source.name,
      ]),
      _SearchScope.all => tr('全部站源 ({0})', [_access.all.length]),
      _SearchScope.pinned => tr('常用置顶 ({0})', [_access.pinned.length]),
    },
    tooltipOf: (scope) => _protectsAdult && scope != _SearchScope.current
        ? tr('当前仅搜索非限制级站源')
        : null,
    onSelect: _selectScope,
  );

  void _fill(String text) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _focus.requestFocus();
    _changed(text);
  }

  Widget _androidPage() => AndroidSearchPage<_SearchScope>(
    key: ValueKey(_accessRevision),
    store: widget.store,
    source: _access.current ?? widget.source,
    controller: _controller,
    focus: _focus,
    hint: _hint,
    autofocus: widget.query.isEmpty,
    available: _targets.isNotEmpty,
    scopes: [
      for (final scope in _scopeOptions)
        CineSegment(
          value: scope,
          label: switch (scope) {
            _SearchScope.current => tr('当前站源'),
            _SearchScope.all => tr('全站聚合'),
            _SearchScope.pinned => tr('置顶源'),
          },
        ),
    ],
    scope: _scope,
    protectedScope: _scope != _SearchScope.current && _protectsAdult,
    submitted: _submitted,
    clipboard: _dismissedClipboard == _clipboardQuery ? null : _clipboardQuery,
    suggestionsPending: _debounce != null,
    suggestions: _suggestions,
    results: _results,
    aggregate: _aggregateProgress,
    resultSource: _resultSource,
    grouped: _grouped,
    onPresentation: _selectPresentation,
    groupsFor: _groups,
    health: _repository.sourceHealth,
    onLoadMore: _aggregate.loadMore,
    onScope: _selectScope,
    onChanged: _changed,
    onSubmit: _submit,
    onFill: _fill,
    onForget: _forget,
    onClearRecent: _confirmClearRecent,
    onDismissClipboard: () =>
        setState(() => _dismissedClipboard = _clipboardQuery),
    onRetryFailed: _aggregate.retryFailed,
    onFilter: (source) => setState(() => _resultSource = source),
    onOpen: _open,
    onMore: (drama) => showSearchDramaActions(context, widget.store, drama),
  );

  @override
  Widget build(BuildContext context) =>
      BackdropGroup(child: Builder(builder: _buildPage));

  Widget _buildPage(BuildContext context) {
    if (isAndroidUi(context)) return _androidPage();
    final field = _targets.isEmpty
        ? Text(tr('搜索'))
        : SearchField(
            hint: _hint,
            controller: _controller,
            focusNode: _focus,
            autofocus: widget.query.isEmpty,
            onChanged: _changed,
            onSubmitted: _submit,
            letterKeyboard: widget.store.televisionKeyboard,
            matches: _suggestionSource == null
                ? null
                : (query) async {
                    final source = _suggestionSource;
                    if (source == null) return const [];
                    return _repository.suggestions(
                      source.id,
                      query,
                      scope: _searchScope,
                    );
                  },
          );
    final television = AppScope.of(context).television;
    return Scaffold(
      appBar: television
          ? null
          : AppBar(
              toolbarHeight: AppScope.isMobilePhone(context)
                  ? 64
                  : kToolbarHeight,
              titleSpacing: 0,
              title: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: field,
              ),
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final margin = desktopContentMargin(context, constraints.maxWidth);
            return Column(
              children: [
                if (television)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      televisionInset,
                      24,
                      televisionInset,
                      0,
                    ),
                    child: field,
                  ),
                if (_scopeOptions.length > 1 &&
                    (television || constraints.maxHeight >= 52))
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    child: _scopeBar(context),
                  ),
                Expanded(
                  child: FadeSwitcher(
                    key: ValueKey((_accessRevision, _results, _submitted)),
                    child: _body(context, margin),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, double margin) {
    final television = AppScope.of(context).television;
    if (_targets.isEmpty) {
      return StatusView(
        key: const ValueKey('unavailable'),
        title: widget.store.canBrowse ? tr('当前用户没有此站源权限') : tr('当前用户没有此操作权限'),
        icon: Icons.search_off_rounded,
      );
    }
    final bottomPad = math.max(
      television ? 27.0 : 16.0 + MediaQuery.paddingOf(context).bottom,
      ShellMetrics.bottomClearanceOf(context),
    );
    final editing = _controller.text.trim() != _submitted;
    if (_suggestions.isNotEmpty && editing) {
      final keyword = _controller.text.trim();
      return ListView(
        key: const ValueKey('suggest'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: television
            ? EdgeInsets.fromLTRB(
                televisionInset,
                8,
                televisionInset,
                bottomPad,
              )
            : EdgeInsets.fromLTRB(margin, 8, margin, bottomPad),
        children: [
          for (final (index, item) in _suggestions.indexed)
            EnterOnce(
              key: ValueKey(index),
              id: item,
              played: _shownSuggestions,
              index: index,
              child: TileFocus(
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  leading: const Icon(Icons.search_rounded),
                  title: _highlightedSuggestion(context, item, keyword),
                  trailing: television
                      ? null
                      : IconButton(
                          tooltip: tr('填入搜索框'),
                          icon: const Icon(
                            Icons.north_west_rounded,
                            size: CineIconSize.md,
                          ),
                          onPressed: () {
                            unawaited(HapticFeedback.selectionClick());
                            _fill(item);
                          },
                        ),
                  onTap: () => _submit(item),
                ),
              ),
            ),
        ],
      );
    }
    if (editing) {
      if (_debounce != null) {
        return StatusView.loading(key: const ValueKey('editing-loading'));
      }
      return StatusView(
        key: const ValueKey('editing'),
        title: tr('提交关键词开始搜索'),
        icon: Icons.search_rounded,
        action: tr('搜索'),
        onAction: () => _submit(_controller.text),
      );
    }
    if (_aggregateProgress case final progress?) {
      return _aggregateBody(context, progress, margin);
    }
    final results = _results;
    if (results == null) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(margin),
      );
    }
    final inset = _resultInset(context) + margin;
    if (results.items.isEmpty) {
      if (results.loading) {
        return DramaGridSkeleton(
          key: const ValueKey('loading'),
          padding: EdgeInsets.fromLTRB(inset, television ? 16 : 8, inset, 0),
          phoneLayout: widget.store.phoneListLayout,
          sourceId: _targets.length == 1 ? _targets.first.id : null,
        );
      }
      if (results.error.isNotEmpty) {
        return StatusView(
          key: const ValueKey('error'),
          title: tr('搜索失败'),
          message: results.error,
          icon: Icons.cloud_off_rounded,
          action: tr('重试'),
          onAction: () => results.reload(force: true),
        );
      }
      return StatusView(
        key: const ValueKey('empty'),
        title: tr('没有找到「{0}」', [_submitted]),
        message: tr('换个关键词试试'),
        icon: Icons.search_off_rounded,
      );
    }
    return ListenableBuilder(
      key: ValueKey(('results', _submitted)),
      listenable: Listenable.merge([
        widget.store.appearanceListenable,
        widget.store.sessionListenable,
        widget.store.historyListenable,
        widget.store.layoutListenable,
        widget.store.preferencesListenable,
      ]),
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) => AutoLoadMore(
          feed: results,
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  television ? 16 : 8,
                  inset,
                  0,
                ),
                sliver: DramaSliverGrid(
                  width: constraints.maxWidth - inset * 2,
                  phoneLayout: widget.store.phoneListLayout,
                  items: results.items,
                  watchedOf: (drama) => widget.store.watched(drama.id) != null,
                  autofocus: television,
                  onOpen: _open,
                  onMore: (drama) =>
                      showSearchDramaActions(context, widget.store, drama),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 8, inset, bottomPad),
                sliver: SliverToBoxAdapter(child: FeedFooter(feed: results)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _aggregateBody(
    BuildContext context,
    AggregateSearchProgress progress,
    double margin,
  ) {
    final baseInset = _resultInset(context);
    final inset = baseInset + margin;
    final television = AppScope.of(context).television;
    final items = progress.resultsFor(_grouped ? '' : _resultSource);
    final sources = progress.matches.keys.toList();
    final caption = progress.complete
        ? tr('在 {0} 个站源中找到 {1} 个结果', [sources.length, progress.totalResults])
        : tr('正在搜索 {0}/{1} 个站源…', [
            progress.searchedSources,
            progress.totalSources,
          ]);
    final failed = progress.failedSources;
    final theme = Theme.of(context);
    final bottomPad = math.max(
      television ? 27.0 : 24.0 + MediaQuery.paddingOf(context).bottom,
      ShellMetrics.bottomClearanceOf(context),
    );
    return ListenableBuilder(
      key: ValueKey(('aggregate', _submitted)),
      listenable: Listenable.merge([
        _repository.sourceHealth,
        widget.store.appearanceListenable,
        widget.store.sessionListenable,
        widget.store.historyListenable,
        widget.store.layoutListenable,
        widget.store.preferencesListenable,
      ]),
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) => AggregatePaging(
          progress: progress,
          loadMore: _aggregate.loadMore,
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 8, inset, 8),
                sliver: SliverToBoxAdapter(
                  child: Semantics(
                    liveRegion: progress.complete,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(caption, style: theme.textTheme.titleSmall),
                        AggregatePresentationToggle(
                          grouped: _grouped,
                          onChanged: _selectPresentation,
                        ),
                        if (!progress.complete)
                          LinearProgressIndicator(
                            value:
                                progress.searchedSources /
                                progress.totalSources,
                          ),
                        if (failed > 0 || _protectsAdult)
                          DefaultTextStyle.merge(
                            style: TextStyle(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (failed > 0)
                                  Wrap(
                                    spacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(tr('{0} 个站源未能完成搜索', [failed])),
                                      TextButton(
                                        onPressed:
                                            progress.complete &&
                                                !progress.loadingMore
                                            ? _aggregate.retryFailed
                                            : null,
                                        child: Text(tr('重试失败')),
                                      ),
                                    ],
                                  ),
                                if (_protectsAdult) Text(tr('当前仅搜索非限制级站源')),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!_grouped && sources.length > 1)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: margin),
                  sliver: SliverToBoxAdapter(
                    child: FilterPills<String>(
                      groupLabel: tr('按结果站源筛选'),
                      padding: EdgeInsets.fromLTRB(baseInset, 0, baseInset, 8),
                      values: ['', ...sources],
                      selected: _resultSource,
                      labelOf: (id) =>
                          id.isEmpty ? tr('全部') : SourceSite.byId(id).name,
                      onSelect: (id) => setState(() => _resultSource = id),
                    ),
                  ),
                ),
              if (items.isNotEmpty && _grouped)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: AggregateGroupSliver(
                    groups: _groups(progress),
                    onOpen: _open,
                  ),
                )
              else if (items.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, 4, inset, 0),
                  sliver: DramaSliverGrid(
                    width: constraints.maxWidth - inset * 2,
                    phoneLayout: widget.store.phoneListLayout,
                    items: items,
                    sourceTagOf: (drama) => SourceSite.byId(drama.source).name,
                    watchedOf: (drama) =>
                        widget.store.watched(drama.id) != null,
                    exploreBlur: true,
                    autofocus: television,
                    onOpen: _open,
                    onMore: (drama) =>
                        showSearchDramaActions(context, widget.store, drama),
                  ),
                )
              else if (!progress.complete)
                SliverFillRemaining(
                  child: DramaGridSkeleton(
                    padding: EdgeInsets.fromLTRB(inset, 8, inset, 0),
                    phoneLayout: widget.store.phoneListLayout,
                  ),
                )
              else
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: StatusView(
                    title: failed > 0
                        ? tr('搜索失败')
                        : tr('没有找到「{0}」', [_submitted]),
                    message: failed == 0 ? tr('换个关键词试试') : null,
                    action: failed > 0 ? tr('重试') : null,
                    onAction: failed > 0 ? _aggregate.retryFailed : null,
                    icon: failed > 0
                        ? Icons.cloud_off_rounded
                        : Icons.search_off_rounded,
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.only(
                  left: margin,
                  right: margin,
                  bottom: bottomPad,
                ),
                sliver: SliverToBoxAdapter(
                  child: AggregateMoreButton(
                    progress: progress,
                    loadMore: _aggregate.loadMore,
                    retry: _aggregate.retryFailed,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recent(double margin) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.sessionListenable,
      widget.store.searchListenable,
      widget.store.sourceListenable,
      _controller,
    ]),
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return FadeSwitcher(child: _recentContent(context, recent, margin));
    },
  );

  Widget _recentContent(
    BuildContext context,
    List<String> recent,
    double margin,
  ) {
    final clipboard = clipboardSearchQuery(
      _clipboardQuery,
      current: _controller.text,
      submitted: _submitted,
    );
    if (recent.isEmpty && clipboard == null) {
      return StatusView(
        key: const ValueKey('empty'),
        title: _hint,
        message: tr('输入剧名或关键词'),
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    return ListView(
      key: const ValueKey('recent'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: television
          ? EdgeInsets.fromLTRB(
              televisionInset,
              8,
              televisionInset,
              math.max(27, ShellMetrics.bottomClearanceOf(context)),
            )
          : EdgeInsets.fromLTRB(
              margin + 16,
              8,
              margin + 16,
              math.max(
                24 + MediaQuery.paddingOf(context).bottom,
                ShellMetrics.bottomClearanceOf(context),
              ),
            ),
      children: [
        if (clipboard != null) ...[
          _clipboardChip(clipboard),
          if (recent.isNotEmpty) const SizedBox(height: 8),
        ],
        if (recent.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('最近搜索'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton(
                  onPressed: _confirmClearRecent,
                  child: Text(tr('清空')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          AnimatedSize(
            duration: Motion.of(context, Motion.medium),
            curve: Motion.enter,
            alignment: Alignment.topLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final query in recent)
                  FocusRing(
                    radius: 8,
                    child: GestureDetector(
                      onLongPress: () => _forget(query),
                      onSecondaryTap: () => _forget(query),
                      child: InputChip(
                        avatar: const Icon(
                          Icons.history_rounded,
                          size: CineIconSize.sm,
                        ),
                        label: Text(query),
                        onPressed: () => _submit(query),
                        onDeleted: television ? null : () => _forget(query),
                        deleteButtonTooltipMessage: tr('删除记录'),
                        deleteIcon: const Icon(
                          Icons.close_rounded,
                          size: CineIconSize.sm,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _clipboardChip(String query) {
    final colors = Theme.of(context).colorScheme;
    final label = tr('粘贴并搜索：「{0}」', [query]);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: FocusRing(
        radius: 8,
        child: ActionChip(
          tooltip: label,
          avatar: Icon(
            Icons.content_paste_go_rounded,
            size: CineIconSize.sm,
            color: colors.onSecondaryContainer,
          ),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          labelStyle: TextStyle(color: colors.onSecondaryContainer),
          backgroundColor: colors.secondaryContainer,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onPressed: () => _submit(query),
        ),
      ),
    );
  }
}
