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
  final _rankings = <String, Map<String, int>>{};
  bool _disposed = false;
  int _recoveryEpoch = 0;
  Timer? _slowTimer;
  bool _slow = false;
  (List<CatalogCategory>, List<RankingBoard>)? _tabInputs;
  List<CatalogCategory> _tabs = const [];

  SourceSite? get source => _catalog?.source;
  DramaFeed? get feed => _feed;
  bool get slow => _slow;
  CatalogCategory get tab => _tab;
  CatalogCategory get selection => selectionFor(_tab);

  CatalogCategory selectionFor(CatalogCategory parent) {
    final child = _childIds[parent.id];
    return child == null ? parent : parent.child(child) ?? parent;
  }

  bool get recommending => _tab.id == recommendTab.id;

  List<CatalogCategory> get tabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    final inputs = (catalog.categories, catalog.boards);
    if (_tabInputs == inputs) return _tabs;
    _tabInputs = inputs;
    final [all, ...genres] = inputs.$1;
    return _tabs = List.unmodifiable([
      if (catalog.recommends) recommendTab,
      all,
      for (final board in inputs.$2) rankingTab(board),
      ...genres,
    ]);
  }

  int? rankOf(Drama drama) => rankIn(selection, drama);
  WatchEntry? get resume => resumeIn(_tab);
  Drama? get featured => featuredIn(_tab);
  List<Drama> get items => itemsIn(selection);

  DramaFeed feedOf(CatalogCategory tab) => _feeds[tab.id] ?? _create(tab);

  int? rankIn(CatalogCategory tab, Drama drama) => _rankings[tab.id]?[drama.id];

  WatchEntry? resumeIn(CatalogCategory tab) {
    if (!store.exploreBanner) return null;
    final source = this.source;
    if (source == null || tab.id != tabs.first.id) return null;
    return store.history
        .where((entry) => entry.drama.source == source.id)
        .firstOrNull;
  }

  Drama? featuredIn(CatalogCategory tab) =>
      store.exploreBanner && tab.id == recommendTab.id && resumeIn(tab) == null
      ? _feeds[tab.id]?.items.firstOrNull
      : null;

  List<Drama> itemsIn(CatalogCategory tab) {
    final items = _feeds[tab.id]?.items ?? const <Drama>[];
    return featuredIn(tab) == null ? items : items.skip(1).toList();
  }

  void select(String id) {
    if (id == _tab.id) return;
    final tab = tabs.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _select(tab);
  }

  void selectChild(String id) {
    if (selection.id == id) return;
    if (id == _tab.id) {
      _childIds.remove(_tab.id);
    } else if (_tab.child(id) != null) {
      _childIds[_tab.id] = id;
    } else {
      return;
    }
    _select(_tab);
  }

  Future<void> refresh() async {
    final catalog = _catalog;
    final feed = _feed;
    if (catalog == null || feed == null) return;
    if (catalog.categories.length == 1) {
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
    final parents = {for (final tab in tabs) tab.id: tab};
    _childIds.removeWhere(
      (parent, child) => parents[parent]?.child(child) == null,
    );
    final ids = {
      for (final tab in parents.values) ...[
        tab.id,
        for (final child in tab.children) child.id,
      ],
    };
    for (final id in _feeds.keys.where((id) => !ids.contains(id)).toList()) {
      final feed = _feeds.remove(id)!;
      if (identical(feed, _feed)) _feed = null;
      feed.dispose();
    }
    _rankings.removeWhere((id, _) => !ids.contains(id));
    final current = parents[_tab.id];
    if (current == null ||
        selectionFor(current).id != selectedId ||
        _feed == null) {
      _select(current ?? tabs.first);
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
    final feed = _feed = feedOf(selection);
    unawaited(feed.ensureLoaded());
    _prefetch();
    _notify();
  }

  DramaFeed _create(CatalogCategory tab) {
    final catalog = _catalog!;
    final board = catalog.boards
        .where((board) => rankingTab(board).id == tab.id)
        .firstOrNull;
    final ranks = _rankings[tab.id] = <String, int>{};
    final feed = _feeds[tab.id] = tab.id == recommendTab.id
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
            cached: () => catalog.cached(tab),
            onFirstPageError: tab.id.isEmpty ? _recoverFirstPage : null,
            load: (page, force) {
              if (page == 1 && catalog == _catalog && tab.id == selection.id) {
                _watchLoading(catalog);
              }
              return _saved(
                catalog.fetch(tab, page: page, lane: _lane(tab), force: force),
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
      (item) => item.id == tab.id || item.child(tab.id) != null,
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
    final candidates = catalog.categories.where(
      (tab) => !tab.local && tab.id.isNotEmpty && !tab.id.startsWith('app:'),
    );
    for (final tab in candidates.take(3)) {
      final candidate = feedOf(tab);
      await candidate.ensureLoaded();
      if (!current()) return;
      if (candidate.failure != null && !_canTryCategory(candidate.failure)) {
        return;
      }
      if (candidate.items.isNotEmpty) {
        _childIds.remove(tab.id);
        _select(tab);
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
      _create(tab);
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
