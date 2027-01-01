import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'drama_feed.dart';
import 'local_store.dart';
import 'models.dart';
import 'ranking_models.dart';
import 'source_catalog.dart';

const recommendTab = CatalogCategory('app:recommend', '推荐');

CatalogCategory rankingTab(RankingBoard board) =>
    CatalogCategory('app:rank:${board.id}', board.name);

class ExploreFeed extends ChangeNotifier {
  ExploreFeed(this.repository, this.store) {
    _storeChanges.addListener(_storeChanged);
    store.historyListenable.addListener(_historyChanged);
    _historyChanged();
    repository.catalogUpdates.addListener(_metadataChanged);
    _open();
  }
  final AppRepository repository;
  final LocalStore store;
  late final _storeChanges = Listenable.merge([
    store.sessionListenable,
    store.sourceListenable,
    store.layoutListenable,
  ]);
  final _watchedIds = ValueNotifier<Set<(String, String)>>({});
  Listenable get watchedChanges => _watchedIds;
  SourceCatalog? _catalog;
  CatalogCategory _tab = CatalogCategory.all;
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  final _childIds = <String, String>{};
  final _groupTabIds = <String, String>{};
  final _filters = <String, Map<String, String>>{};
  final _filteredIds =
      <String, ({String category, Map<String, String> filters})>{};
  final _optionLists = <CatalogCategory, List<CatalogCategory>>{};
  final _filterQueries = Expando<String>();
  List<Drama>? _featuredInput;
  List<Drama> _featuredItems = const [];
  String _groupId = '';
  List<CatalogCategory> _groups = const [];
  (List<CatalogCategory>, List<RankingBoard>)? _navigationInputs;
  final _rankings = <String, Map<String, int>>{};
  bool _disposed = false;
  int _recoveryEpoch = 0;
  Timer? _slowTimer;
  bool _slow = false;
  (List<CatalogCategory>, List<RankingBoard>, String)? _tabInputs;
  List<CatalogCategory> _tabs = const [];

  SourceSite? get source => _catalog?.source;
  DramaFeed? get feed => _feed;
  bool get slow => _slow;
  CatalogCategory get tab => _tab;
  CatalogCategory get selection => selectionFor(_tab);

  CatalogCategory _childFor(CatalogCategory parent) {
    final rememberedId = _childIds[parent.id];
    final remembered = rememberedId == null ? null : parent.child(rememberedId);
    if (remembered != null) return remembered;
    return parent.isContainer ? parent.children.first : parent;
  }

  CatalogCategory selectionFor(CatalogCategory parent) {
    final child = _childFor(parent);
    if (identical(child, parent)) return parent;
    return selectionFor(child);
  }

  CatalogCategory get child => _childFor(_tab);
  List<CatalogCategory> get subcategories => _options(_tab);
  bool get hasFilters => leaves.isNotEmpty || selection.filters.isNotEmpty;
  List<CatalogCategory> get leaves =>
      identical(child, _tab) ? const [] : _options(child);
  bool get showSubcategories =>
      _tab.children.isNotEmpty &&
      !(_tab.isContainer &&
          _tab.children.length == 1 &&
          _tab.children.first.children.isEmpty);
  List<CatalogCategory> _options(CatalogCategory parent) =>
      parent.children.isEmpty
      ? const []
      : _optionLists.putIfAbsent(
          parent,
          () => List.unmodifiable([
            if (parent.selectable) parent,
            ...parent.children,
          ]),
        );
  Map<String, String> get selectedFilters => filtersFor(selection);
  Map<String, String> filtersFor(CatalogCategory category) =>
      _filters[category.id] ?? const {};
  Map<String, String> pageFiltersFor(CatalogCategory category) {
    final filters = filtersFor(category);
    return category.id == selection.id ||
            filters.isEmpty ||
            _feeds.containsKey(feedKey(category, filters))
        ? filters
        : const {};
  }

  String feedKey(CatalogCategory category, [Map<String, String>? filters]) {
    final selected = filters ?? filtersFor(category);
    if (selected.isEmpty) return category.id;
    final query = _filterQueries[selected] ??= (() {
      final keys = selected.keys.toList()..sort();
      return Uri(
        queryParameters: {for (final key in keys) key: selected[key]!},
      ).query;
    })();
    return '${category.id}|filters:$query';
  }

  void _navigation() {
    final catalog = _catalog;
    if (catalog == null) return;
    final inputs = (catalog.categories, catalog.boards);
    if (_navigationInputs == inputs) return;
    _navigationInputs = inputs;
    _optionLists.clear();
    final remote = inputs.$1
        .where((item) => !item.local && item.id.isNotEmpty)
        .toList();
    _groups = remote.length >= 2 && inputs.$1.every((item) => item.isContainer)
        ? List.unmodifiable(remote)
        : const [];
    if (_groups.isNotEmpty && !_groups.any((item) => item.id == _groupId)) {
      _groupId = _groups.first.id;
    }
    if (_groups.isEmpty) _groupId = '';
  }

  List<CatalogCategory> get groups {
    _navigation();
    return _groups;
  }

  CatalogCategory? get group {
    _navigation();
    return _groups.where((item) => item.id == _groupId).firstOrNull;
  }

  bool get recommending => _tab.id == recommendTab.id;

  List<CatalogCategory> get tabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    _navigation();
    final inputs = (catalog.categories, catalog.boards, _groupId);
    if (_tabInputs == inputs) return _tabs;
    _tabInputs = inputs;
    final selectedGroup = group;
    if (selectedGroup != null) {
      if (selectedGroup.id != _groups.first.id) {
        return _tabs = selectedGroup.children;
      }
      return _tabs = List.unmodifiable([
        if (catalog.recommends) recommendTab,
        for (final board in inputs.$2) rankingTab(board),
        ...selectedGroup.children,
      ]);
    }
    final categories = inputs.$1;
    return _tabs = List.unmodifiable([
      if (catalog.recommends) recommendTab,
      for (final item in categories)
        if (item.id.isEmpty) item,
      for (final board in inputs.$2) rankingTab(board),
      for (final item in categories)
        if (item.id.isNotEmpty) item,
    ]);
  }

  void selectGroup(String id) {
    if (id == _groupId || !groups.any((item) => item.id == id)) return;
    _groupTabIds[_groupId] = _tab.id;
    _groupId = id;
    final remembered = _groupTabIds[id];
    final options = tabs;
    _select(
      options.where((tab) => tab.id == remembered).firstOrNull ??
          options.firstOrNull ??
          CatalogCategory.all,
    );
  }

  void selectLeaf(String id) => _selectChildOf(child, id);

  void setFilters(Map<String, String> filters) {
    final category = selection;
    final keys = filters.keys.toList()..sort();
    final normalized = <String, String>{};
    for (final key in keys) {
      final filter = category.filters
          .where((item) => item.key == key)
          .firstOrNull;
      final value = filters[key]!;
      if (value.isNotEmpty &&
          filter != null &&
          filter.options.any((item) => item.value == value)) {
        normalized[key] = value;
      }
    }
    if (mapEquals(normalized, selectedFilters)) return;
    if (normalized.isEmpty) {
      _filters.remove(category.id);
    } else {
      _filters[category.id] = Map.unmodifiable(normalized);
    }
    _select(_tab);
  }

  int? rankOf(Drama drama) => rankIn(selection, drama);
  WatchEntry? get resume => resumeIn(_tab);
  Drama? get featured => featuredIn(_tab);
  List<Drama> get items => itemsIn(selection);

  DramaFeed feedOf(CatalogCategory tab, {Map<String, String>? filters}) {
    final selected = filters ?? filtersFor(tab);
    final key = feedKey(tab, selected);
    if (selected.isNotEmpty) {
      _filteredIds.remove(key);
      _filteredIds[key] = (category: tab.id, filters: selected);
    }
    final feed = _feeds[key] ?? _create(tab, selected);
    if (selected.isNotEmpty) _trimFilteredFeeds();
    return feed;
  }

  void _trimFilteredFeeds() {
    if (_filteredIds.isEmpty) return;
    var inactive = _filteredIds.keys
        .where((key) => _feeds[key] != _feed)
        .length;
    for (final key in _filteredIds.keys.toList()) {
      if (inactive <= 24) break;
      if (_feeds[key] == _feed) continue;
      _filteredIds.remove(key);
      _feeds.remove(key)!.dispose();
      inactive--;
    }
  }

  int? rankIn(CatalogCategory tab, Drama drama) => _rankings[tab.id]?[drama.id];

  WatchEntry? resumeIn(CatalogCategory tab) {
    if (!store.exploreBanner) return null;
    final source = this.source;
    final options = tabs;
    if (source == null ||
        options.isEmpty ||
        _groups.isNotEmpty && _groupId != _groups.first.id ||
        tab.id != options.first.id &&
            options.first.findDescendant(tab.id) == null) {
      return null;
    }
    return store.history
        .where((entry) => entry.drama.source == source.id)
        .firstOrNull;
  }

  Drama? featuredIn(CatalogCategory tab) =>
      store.exploreBanner && tab.id == recommendTab.id && resumeIn(tab) == null
      ? _feeds[tab.id]?.items.firstOrNull
      : null;

  List<Drama> itemsIn(CatalogCategory tab, {Map<String, String>? filters}) {
    final items = _feeds[feedKey(tab, filters)]?.items ?? const <Drama>[];
    if (featuredIn(tab) == null) return items;
    if (!identical(items, _featuredInput)) {
      _featuredInput = items;
      _featuredItems = List.unmodifiable(items.skip(1));
    }
    return _featuredItems;
  }

  void select(String id) {
    if (id == _tab.id) return;
    final tab = tabs.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _select(tab);
  }

  void selectChild(String id) => _selectChildOf(_tab, id);

  void _selectChildOf(CatalogCategory parent, String id) {
    if (_childFor(parent).id == id) return;
    if (id == parent.id && parent.selectable) {
      _childIds.remove(parent.id);
    } else if (parent.child(id) != null) {
      _childIds[parent.id] = id;
    } else {
      return;
    }
    _select(_tab);
  }

  Future<void> refresh() async {
    final catalog = _catalog;
    final feed = _feed;
    if (catalog == null || feed == null) return;
    if (catalog.categories.length <= 1) {
      unawaited(_loadCategories(catalog, force: true));
    }
    await feed.reload(force: true);
  }

  void _open() {
    final id = store.source;
    if (id == _catalog?.source.id) return;
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    _dropFeeds();
    _tabInputs = null;
    _navigationInputs = null;
    _groups = const [];
    _tabs = const [];
    if (id.isEmpty) {
      _catalog = null;
      return;
    }
    final catalog = _catalog = SourceCatalog(repository, SourceSite.byId(id));
    _select(catalog.recommends ? recommendTab : CatalogCategory.all);
    unawaited(_loadCategories(catalog));
  }

  Future<void> _loadCategories(
    SourceCatalog catalog, {
    bool force = false,
  }) async {
    try {
      await catalog.loadCategories(
        force: force,
        onUpdated: () => _categoriesUpdated(catalog),
      );
    } catch (_) {}
    _categoriesUpdated(catalog);
  }

  void _categoriesUpdated(SourceCatalog catalog) {
    if (_disposed || catalog != _catalog) return;
    _tabInputs = null;
    final selectedId = selection.id;
    final allTabs = groups.isEmpty
        ? tabs
        : [
            if (catalog.recommends) recommendTab,
            for (final board in catalog.boards) rankingTab(board),
            for (final group in groups) ...group.children,
          ];
    final nodes = <String, CatalogCategory>{};
    void collect(CatalogCategory item) {
      nodes[item.id] = item;
      for (final child in item.children) {
        collect(child);
      }
    }

    for (final tab in allTabs) {
      collect(tab);
    }
    _childIds.removeWhere(
      (parent, child) => nodes[parent]?.child(child) == null,
    );
    final ids = nodes.keys.toSet();
    for (final key in _feeds.keys.where((key) {
      final filtered = _filteredIds[key];
      final category = nodes[filtered?.category ?? key];
      if (category == null) return true;
      return filtered != null &&
          filtered.filters.entries.any(
            (entry) => !category.filters.any(
              (filter) =>
                  filter.key == entry.key &&
                  filter.options.any((option) => option.value == entry.value),
            ),
          );
    }).toList()) {
      final feed = _feeds.remove(key)!;
      _filteredIds.remove(key);
      if (identical(feed, _feed)) _feed = null;
      feed.dispose();
    }
    _filters.removeWhere((id, _) => !ids.contains(id));
    for (final entry in _filters.entries.toList()) {
      final category = nodes[entry.key]!;
      final retained = <String, String>{};
      for (final filter in category.filters) {
        final value = entry.value[filter.key];
        if (value != null &&
            filter.options.any((option) => option.value == value)) {
          retained[filter.key] = value;
        }
      }
      if (retained.isEmpty) {
        _filters.remove(entry.key);
      } else {
        _filters[entry.key] = Map.unmodifiable(retained);
      }
    }
    _rankings.removeWhere((id, _) => !ids.contains(id));
    final current = tabs.where((tab) => tab.id == _tab.id).firstOrNull;
    if (current == null ||
        selectionFor(current).id != selectedId ||
        _feed == null ||
        _feeds[feedKey(selectionFor(current))] != _feed) {
      _select(current ?? tabs.firstOrNull ?? CatalogCategory.all);
      return;
    }
    _tab = current;
    _prefetch();
    _notify();
  }

  void _select(CatalogCategory tab) {
    _clearSlow();
    _recoveryEpoch++;
    _tab = tab;
    if (_groupId.isNotEmpty) _groupTabIds[_groupId] = tab.id;
    final feed = _feed = feedOf(selection);
    _trimFilteredFeeds();
    unawaited(feed.ensureLoaded());
    _prefetch();
    _notify();
  }

  DramaFeed _create(CatalogCategory tab, Map<String, String> filters) {
    final catalog = _catalog!;
    final board = catalog.boards
        .where((board) => rankingTab(board).id == tab.id)
        .firstOrNull;
    final ranks = _rankings[tab.id] = <String, int>{};
    final feed = _feeds[feedKey(tab, filters)] = tab.id == recommendTab.id
        ? DramaFeed(
            cumulative: true,
            cached: catalog.cachedRecommendations,
            onFirstPageError: _recoverFirstPage,
            load: (page, force) =>
                _saved(catalog.recommendations(more: page > 1, force: force)),
          )
        : board != null
        ? DramaFeed(
            load: (page, force) =>
                _saved(_ranking(catalog, board, ranks, page, force)),
          )
        : DramaFeed(
            cached: () => catalog.cached(tab, filters: filters),
            onFirstPageError: tab.id.isEmpty ? _recoverFirstPage : null,
            load: (page, force) {
              if (page == 1 && catalog == _catalog && tab.id == selection.id) {
                _watchLoading(catalog);
              }
              return _saved(
                catalog.fetch(
                  tab,
                  page: page,
                  lane: _lane(tab),
                  force: force,
                  filters: filters,
                ),
              );
            },
          );
    unawaited(feed.reload());
    feed.addListener(() => _feedChanged(feed));
    return feed;
  }

  String _lane(CatalogCategory tab) {
    if (tab.id == selection.id) return '';
    final tabs = this.tabs;
    final index = tabs.indexWhere(
      (item) => item.id == tab.id || item.findDescendant(tab.id) != null,
    );
    final current = tabs.indexWhere((item) => item.id == _tab.id);
    return index < current ? 'behind' : 'ahead';
  }

  static final _catalogError = RegExp(
    r'列表(?:数据|數據)?解析失[败敗]$|[没沒]有分[类類]$|^内容分类无效$',
  );

  bool _canTryCategory(Object? error) =>
      error is AppFailure &&
      error.code.isEmpty &&
      error.retryAt == null &&
      _catalogError.hasMatch(error.message.trim());

  Future<void> _recoverFirstPage(DramaFeed origin, Object error) async {
    if (origin != _feed || !_canTryCategory(error)) return;
    final catalog = _catalog!;
    final epoch = _recoveryEpoch;
    bool current() =>
        _feed == origin && origin.loading && _recoveryEpoch == epoch;
    await catalog.loadCategories();
    if (!current()) return;
    Iterable<CatalogCategory> selectable(List<CatalogCategory> nodes) sync* {
      for (final node in nodes) {
        if (node.selectable &&
            !node.local &&
            node.id.isNotEmpty &&
            !node.id.startsWith('app:')) {
          yield node;
        }
        yield* selectable(node.children);
      }
    }

    final candidates = selectable(catalog.categories);
    for (final tab in candidates.take(3)) {
      final candidate = feedOf(tab);
      await candidate.ensureLoaded();
      if (!current()) return;
      if (candidate.failure != null && !_canTryCategory(candidate.failure)) {
        return;
      }
      if (candidate.items.isNotEmpty) {
        final owner = groups
            .where((group) => group.findDescendant(tab.id) != null)
            .firstOrNull;
        if (owner != null) _groupId = owner.id;
        final parent = tabs.firstWhere(
          (parent) =>
              parent.id == tab.id || parent.findDescendant(tab.id) != null,
        );
        void rememberPath(CatalogCategory node) {
          if (node.id == tab.id) {
            _childIds.remove(node.id);
            return;
          }
          final child = node.children.firstWhere(
            (child) =>
                child.id == tab.id || child.findDescendant(tab.id) != null,
          );
          _childIds[node.id] = child.id;
          rememberPath(child);
        }

        rememberPath(parent);
        _select(parent);
        return;
      }
    }
  }

  void _feedChanged(DramaFeed feed) {
    if (!identical(feed, _feed)) return;
    if (feed.loading) _recoveryEpoch++;
    _clearSlow();
    final catalog = _catalog;
    if (catalog != null &&
        feed.items.isEmpty &&
        !feed.loading &&
        feed.error.isNotEmpty) {
      _recoverCategories(catalog);
    }
    _prefetch();
    _notify();
  }

  void _clearSlow() {
    _slowTimer?.cancel();
    _slowTimer = null;
    _slow = false;
  }

  void _watchLoading(SourceCatalog catalog) {
    final feed = _feed;
    if (feed == null || feed.items.isNotEmpty) {
      return;
    }
    _slowTimer = Timer(const Duration(seconds: 8), () {
      if (_disposed ||
          feed != _feed ||
          !feed.loading ||
          feed.items.isNotEmpty) {
        return;
      }
      _slow = true;
      _recoverCategories(catalog);
      _notify();
    });
  }

  void _recoverCategories(SourceCatalog catalog) {
    if (_tab.id.isEmpty && catalog.categories.length == 1) {
      unawaited(_loadCategories(catalog));
    }
  }

  void _prefetch() {
    final feed = _feed;
    if (feed == null ||
        feed.loading ||
        feed.loadingMore ||
        feed.items.isEmpty ||
        feed.error.isNotEmpty) {
      return;
    }
    final tabs = this.tabs;
    final index = tabs.indexWhere((tab) => tab.id == _tab.id);
    if (index < 0) return;
    for (final neighbor in [index - 1, index + 1]) {
      if (neighbor < 0 || neighbor >= tabs.length) continue;
      final tab = selectionFor(tabs[neighbor]);
      if (_feeds.containsKey(tab.id)) continue;
      _create(tab, const {});
    }
  }

  Future<CatalogPage> _ranking(
    SourceCatalog catalog,
    RankingBoard board,
    Map<String, int> ranks,
    int page,
    bool force,
  ) async {
    final result = await catalog.ranking(board, page: page, force: force);
    for (final item in result.items) {
      ranks[item.drama.id] = item.rank;
    }
    return CatalogPage(
      [for (final item in result.items) item.drama],
      hasMore: result.hasMore,
      warning: result.warning,
      page: result.page,
    );
  }

  Future<CatalogPage> _saved(Future<CatalogPage> request) async {
    final catalog = _catalog;
    final page = await request;
    if (!_disposed && catalog == _catalog && page.items.isNotEmpty) {
      unawaited(store.refreshDramas(page.items).catchError((Object _) {}));
    }
    return page;
  }

  void _historyChanged() {
    final ids = {
      for (final entry in store.history) (entry.drama.source, entry.drama.id),
    };
    if (!setEquals(ids, _watchedIds.value)) _watchedIds.value = ids;
  }

  void _storeChanged() {
    _open();
    _notify();
  }

  void _metadataChanged() {
    final drama = repository.catalogUpdates.latest;
    if (drama == null || drama.source != source?.id) return;
    _catalog?.remember([drama]);
    for (final feed in _feeds.values) {
      feed.update(drama);
    }
    unawaited(store.refreshDrama(drama).catchError((Object _) {}));
  }

  void _dropFeeds() {
    _clearSlow();
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
    _childIds.clear();
    _groupTabIds.clear();
    _filters.clear();
    _filteredIds.clear();
    _groupId = '';
    _optionLists.clear();
    _featuredInput = null;
    _featuredItems = const [];
    _rankings.clear();
    _feed = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _storeChanges.removeListener(_storeChanged);
    store.historyListenable.removeListener(_historyChanged);
    _watchedIds.dispose();
    repository.catalogUpdates.removeListener(_metadataChanged);
    _dropFeeds();
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    super.dispose();
  }
}
