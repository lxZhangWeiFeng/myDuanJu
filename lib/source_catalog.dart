import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart' show VoidCallback;

import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

final _categorySpaces = RegExp(r'\s+');
final _invalidCategoryCharacters = RegExp(r'[|/\\\x00\r\n]');

bool _validRemoteCategoryId(String id) =>
    id.isNotEmpty &&
    id.trim() == id &&
    utf8.encode(id).length <= 128 &&
    !_invalidCategoryCharacters.hasMatch(id) &&
    !id.startsWith('app:') &&
    !id.startsWith('local:');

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
  Future<void>? _categoryRead;
  int _categoryGeneration = 0;

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories => _categories ??= _buildCategories();

  List<CatalogCategory> _buildCategories() {
    final names = <String>{};
    final depths = <String, int>{};
    bool validNode(CatalogCategory item, int depth) =>
        depth <= 3 &&
        (_validRemoteCategoryId(item.id) || depth == 1 && item.id.isEmpty) &&
        (item.name.trim().isNotEmpty || depth == 1 && item.id.isEmpty) &&
        (item.selectable ||
            item.children.any((child) => validNode(child, depth + 1)));
    void reserve(List<CatalogCategory> items, int depth) {
      if (depth > 3) return;
      for (final item in items) {
        if (!validNode(item, depth)) {
          continue;
        }
        final previous = depths[item.id];
        if (previous != null && previous <= depth) continue;
        depths[item.id] = depth;
        reserve(item.children, depth + 1);
      }
    }

    reserve(_remote, 1);
    final ids = <String>{};
    final topNames = <String>{};
    List<CatalogCategory> clean(List<CatalogCategory> items, int depth) {
      if (depth > 3) return const [];
      final result = <CatalogCategory>[];
      for (final item in items) {
        if (!validNode(item, depth) ||
            depths[item.id] != depth ||
            !ids.add(item.id)) {
          continue;
        }
        final children = clean(item.children, depth + 1);
        if (item.isContainer && children.isEmpty) continue;
        final name = item.id.isEmpty && item.name.trim().isEmpty
            ? CatalogCategory.all.name
            : categoryName(item.name);
        if (depth == 1 && children.isEmpty && !topNames.add(name)) continue;
        if (depth == 1) topNames.add(name);
        names.add(name);
        result.add(
          CatalogCategory(
            item.id,
            name,
            selectable: item.selectable,
            layout: item.layout,
            group: item.group,
            filters: List.unmodifiable(item.filters),
            children: List.unmodifiable(children),
          ),
        );
      }
      return result;
    }

    final remote = clean(_remote, 1);
    final all = remote.where((item) => item.id.isEmpty).firstOrNull;
    bool hasTopics(CatalogCategory item) =>
        item.id.startsWith(topicPrefix) || item.children.any(hasTopics);
    final remoteNodes = remote.where((item) => item.id.isNotEmpty);
    final grouped =
        remoteNodes.isNotEmpty && remoteNodes.every((item) => item.isContainer);
    final includeAll =
        !(_remote is CatalogCategories &&
            !(_remote as CatalogCategories).includeAll) &&
        !(!_remote.any((item) => item.id.isEmpty) && grouped);
    final local = remote.any(hasTopics) || grouped
        ? const <String>[]
        : ({
            for (final drama in _library.values) categoryName(drama.category),
          }.where(names.add).toList()..sort());
    return List.unmodifiable([
      if (includeAll) all ?? CatalogCategory.all,
      for (final item in remote)
        if (item.id.isNotEmpty) item,
      for (final name in local)
        CatalogCategory('local:$name', name, local: true),
    ]);
  }

  Future<void> loadCategories({bool force = false, VoidCallback? onUpdated}) {
    if (force) _categoryRead = null;
    return _categoryRead ??= _loadCategories(
      ++_categoryGeneration,
      force,
      onUpdated,
    );
  }

  Future<void> _loadCategories(
    int generation,
    bool force,
    VoidCallback? onUpdated,
  ) async {
    void notifyUpdated() {
      if (generation != _categoryGeneration) return;
      try {
        onUpdated?.call();
      } catch (_) {}
    }

    try {
      await Future.wait([
        _loadLibrary().whenComplete(notifyUpdated),
        _loadBoards(generation).whenComplete(notifyUpdated),
        _loadRemoteCategories(generation, force: force),
      ]);
    } catch (_) {
      if (generation == _categoryGeneration) _categoryRead = null;
      rethrow;
    }
  }

  Future<void> _loadLibrary() async {
    try {
      await _cached('');
    } catch (_) {}
  }

  Future<void> _loadBoards(int generation) async {
    try {
      final boards = await repository.rankingBoards();
      if (generation != _categoryGeneration) return;
      _boards = [
        for (final board in boards)
          if (board.source == source.id) board,
      ];
    } catch (_) {}
  }

  Future<void> _loadRemoteCategories(
    int generation, {
    required bool force,
  }) async {
    final categories = await repository.categories(source.id, force: force);
    if (generation != _categoryGeneration) return;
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
      if (drama.source != source.id || drama.isCollection) continue;
      final previous = _library[drama.id];
      final updated = previous?.merge(drama) ?? drama;
      _library[drama.id] = updated;
      if (previous?.category != updated.category) _categories = null;
    }
  }

  Future<CatalogPage> _readCache(
    String category, {
    Map<String, String> filters = const {},
  }) async {
    final page = await repository.cached(
      source.id,
      category: category,
      filters: filters,
    );
    if (filters.isEmpty &&
        (category.isEmpty ||
            categories.any(
              (item) =>
                  item.id == category || item.findDescendant(category) != null,
            ))) {
      remember(page.items);
    }
    return page;
  }

  Future<CatalogPage> _cached(String category) => category.isNotEmpty
      ? _readCache(category)
      : _libraryRead ??= _readCache(category).whenComplete(() {
          _libraryRead = null;
        });

  Future<CatalogPage> cached(
    CatalogCategory category, {
    Map<String, String> filters = const {},
  }) async => _within(
    category,
    await (filters.isEmpty
        ? _cached(_request(category))
        : _readCache(_request(category), filters: filters)),
  );

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    Map<String, String> filters = const {},
    bool force = false,
  }) async {
    final key = _request(category);
    final result = await repository.catalog(
      source.id,
      category: key,
      filters: filters,
      page: page,
      lane: lane,
      force: force,
    );
    if (filters.isEmpty &&
        (category.local ||
            categories.any(
              (item) =>
                  item.id == category.id ||
                  item.findDescendant(category.id) != null,
            ))) {
      remember(result.items);
    }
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
    bool force = false,
  }) async {
    final result = await repository.catalog(
      source.id,
      query: query,
      searchScope: scope,
      force: force,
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
