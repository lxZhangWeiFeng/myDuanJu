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
    final remote = <CatalogCategory>[];
    final parentIds = <String>{};
    final ids = {
      for (final category in _remote)
        if (_validRemoteCategoryId(category.id)) category.id,
    };
    final childNames = <String>{};
    for (final category in _remote) {
      if (!_validRemoteCategoryId(category.id) || !parentIds.add(category.id)) {
        continue;
      }
      final name = categoryName(category.name);
      final children = <CatalogCategory>[];
      final childIds = <String>{};
      for (final child in category.children) {
        if (!_validRemoteCategoryId(child.id) ||
            child.name.trim().isEmpty ||
            ids.contains(child.id) ||
            !childIds.add(child.id)) {
          continue;
        }
        children.add(CatalogCategory(child.id, categoryName(child.name)));
      }
      if (children.isEmpty && names.contains(name)) continue;
      names.add(name);
      ids.addAll(childIds);
      childNames.addAll(children.map((child) => child.name));
      remote.add(
        CatalogCategory(
          category.id,
          name,
          children: List.unmodifiable(children),
        ),
      );
    }
    names.addAll(childNames);
    final topics = remote.any(
      (category) =>
          category.id.startsWith(topicPrefix) ||
          category.children.any((child) => child.id.startsWith(topicPrefix)),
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
      if (drama.source != source.id) continue;
      final previous = _library[drama.id];
      final updated = previous?.merge(drama) ?? drama;
      _library[drama.id] = updated;
      if (previous?.category != updated.category) _categories = null;
    }
  }

  Future<CatalogPage> _readCache(String category) async {
    final page = await repository.cached(source.id, category: category);
    remember(page.items);
    return page;
  }

  Future<CatalogPage> _cached(String category) => category.isNotEmpty
      ? _readCache(category)
      : _libraryRead ??= _readCache(category).whenComplete(() {
          _libraryRead = null;
        });

  Future<CatalogPage> cached(CatalogCategory category) async =>
      _within(category, await _cached(_request(category)));

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,
  }) async {
    final key = _request(category);
    final result = await repository.catalog(
      source.id,
      category: key,
      page: page,
      lane: lane,
      force: force,
    );
    remember(result.items);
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
