import 'package:flutter/foundation.dart' show VoidCallback;

import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

final _categorySpaces = RegExp(r'\s+');

String categoryName(String name) {
  final trimmed = name.trim();
  final compact = trimmed.replaceAll(_categorySpaces, '');
  return switch (compact) {
    'AI成人短剧' || 'AI短剧' => 'AI 短剧',
    'AI成人漫剧' || 'AI漫剧' => 'AI 漫剧',
    'AI换脸' => 'AI 换脸',
    'AI魔改' => 'AI 魔改',
    'AI剧' => 'AI 剧',
    '' => '未分类',
    _ => trimmed,
  };
}

class SourceCatalog {
  SourceCatalog(this.repository, this.source);
  final AppRepository repository;
  final SourceSite source;
  List<CatalogCategory> _remote = const [];
  List<RankingBoard> _boards = const [];
  List<CatalogCategory>? _categories;
  final _library = <String, Drama>{};
  Future<CatalogPage>? _libraryRead;
  int _pythonRequest = 0;
  int _pythonCategoryRequest = 0;

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories => _categories ??= _buildCategories();

  List<CatalogCategory> _buildCategories() {
    final names = <String>{};
    final remote = <CatalogCategory>[];
    for (final category in _remote) {
      if (category.id.isEmpty) continue;
      final name = categoryName(category.name);
      if (names.add(name)) remote.add(CatalogCategory(category.id, name));
    }
    final topics = remote.any(
      (category) => category.id.startsWith(topicPrefix),
    );
    final local = topics
        ? const <String>[]
        : ({
            for (final drama in _library.values) categoryName(drama.category),
          }.where(names.add).toList()..sort());
    return List.unmodifiable([
      CatalogCategory.all,
      ...remote,
      for (final name in local)
        CatalogCategory('local:$name', name, local: true),
    ]);
  }

  Future<void> loadCategories({
    bool force = false,
    VoidCallback? onUpdated,
  }) async {
    if (source.python && force) {
      await _loadRemoteCategories(force: true);
      return;
    }

    void notifyUpdated() {
      try {
        onUpdated?.call();
      } catch (_) {}
    }

    await Future.wait([
      _loadLibrary().whenComplete(notifyUpdated),
      if (!source.python) _loadBoards().whenComplete(notifyUpdated),
      if (!source.python) _loadRemoteCategories(force: force),
    ]);
  }

  Future<void> _loadLibrary() async {
    try {
      await _cached('');
    } catch (_) {}
  }

  Future<void> _loadBoards() async {
    try {
      _boards = [
        for (final board in await repository.rankingBoards())
          if (board.source == source.id) board,
      ];
    } catch (_) {}
  }

  Future<void> _loadRemoteCategories({required bool force}) async {
    final request = source.python ? ++_pythonCategoryRequest : null;
    final categories = await repository.categories(source.id, force: force);
    if (request != null && request != _pythonCategoryRequest) return;
    _remote = categories;
    _categories = null;
  }

  Future<RankingPage> ranking(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) => repository.rankings(board, page: page, force: force);

  void remember(Iterable<Drama> items) {
    for (final drama in items) {
      if (drama.source != source.id) continue;
      final previous = _library[drama.id];
      final updated = previous?.merge(drama) ?? drama;
      _library[drama.id] = updated;
      if (previous?.category != updated.category) _categories = null;
    }
  }

  void _rememberPage(CatalogPage page, String category, {bool cached = false}) {
    if (source.python &&
        category.isEmpty &&
        page.categories.isNotEmpty &&
        (!cached || _remote.every((item) => item.id.isEmpty))) {
      _remote = page.categories;
      _categories = null;
    }
    remember(page.items);
  }

  Future<CatalogPage> _readCache(String category) async {
    final read = repository.cached(source.id, category: category);
    final page = await (source.python
        ? read.timeout(const Duration(seconds: 3))
        : read);
    _rememberPage(page, category, cached: true);
    return page;
  }

  Future<CatalogPage> _cached(String category) => category.isNotEmpty
      ? _readCache(category)
      : _libraryRead ??= _readCache(category).whenComplete(() {
          _libraryRead = null;
        });

  Future<CatalogPage> cached(CatalogCategory category) async =>
      _within(category, await _cached(_request(category)));

  Future<void> cancelPage() {
    _pythonRequest++;
    return repository.cancelCatalog(source: source.id);
  }

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,
  }) async {
    final key = _request(category);
    final request = source.python ? ++_pythonRequest : null;
    if (source.python && key.isEmpty && page == 1) _pythonCategoryRequest++;
    final result = await repository.catalog(
      source.id,
      category: key,
      page: page,
      lane: lane,
      force: force,
      timeout: source.python && page == 1
          ? Duration(seconds: force ? 50 : 40)
          : null,
    );
    if (request != null && request != _pythonRequest) {
      return CatalogPage(const []);
    }
    _rememberPage(result, key);
    return _within(category, result);
  }

  Future<CatalogPage> cachedRecommendations() => source.recommends
      ? repository.cachedRecommendations(source.id, recommendGenre)
      : Future.value(CatalogPage(const []));

  Future<CatalogPage> recommendations({
    bool more = false,
    bool force = false,
  }) => repository.recommendations(
    source.id,
    recommendGenre,
    more: more,
    force: force,
  );

  Future<CatalogPage> search(
    String query, {
    int page = 1,
    String scope = '',
    Duration? timeout,
  }) async {
    final result = await repository.catalog(
      source.id,
      query: query,
      searchScope: scope,
      page: page,
      timeout: timeout,
    );
    return CatalogPage(
      result.items,
      hasMore: source.pagedSearch && result.hasMore,
      warning: result.warning,
      page: result.page,
      fresh: result.fresh,
    );
  }

  String _request(CatalogCategory category) =>
      category.local ? '' : category.id;

  CatalogPage _within(CatalogCategory category, CatalogPage page) {
    if (!category.local) return page;
    return CatalogPage(
      [
        for (final drama in _library.values)
          if (categoryName(drama.category) == category.name) drama,
      ],
      hasMore: page.hasMore,
      warning: page.warning,
      page: page.page,
      fresh: page.fresh,
    );
  }
}
