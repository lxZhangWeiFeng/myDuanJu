import 'package:flutter/foundation.dart';

import 'models.dart';

typedef PageLoader = Future<CatalogPage> Function(int page, bool force);

class DramaFeed extends ChangeNotifier {
  DramaFeed({
    required this.load,
    this.cached,
    this.cumulative = false,
    this.onFirstPageError,
  });
  final PageLoader load;
  final Future<CatalogPage> Function()? cached;
  final bool cumulative;
  final Future<void> Function(DramaFeed feed, Object error)? onFirstPageError;

  List<Drama> _items = const [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  Object? _failure;
  Future<void>? _reload;
  String _warning = '';
  String _note = '';
  String _layout = '';
  CatalogCategoryMeta? _categoryMeta;
  int _next = 1;
  int _generation = 0;
  bool _disposed = false;
  bool _hasEntryLayouts = false;

  List<Drama> get items => _items;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  Object? get failure => _failure;
  String get error => _failure?.toString() ?? _warning;
  String get warning => _warning;
  String get note => _note;
  String get layout => _layout;
  bool get hasEntryLayouts => _hasEntryLayouts;
  CatalogCategoryMeta? get categoryMeta => _categoryMeta;
  bool get canLoadMore =>
      !_disposed && _hasMore && !_loading && !_loadingMore && error.isEmpty;

  Future<void> ensureLoaded() async {
    if (_loading) {
      await _reload;
    } else if (_items.isEmpty) {
      await reload();
    }
  }

  Future<void> reload({bool force = false}) => _reload = _loadFirstPage(force);

  Future<void> _loadFirstPage(bool force) async {
    if (_disposed) return;
    final generation = ++_generation;
    _loading = true;
    _loadingMore = false;
    _failure = null;
    _warning = '';
    _notify();
    if (!force && cached != null) {
      try {
        final page = await cached!();
        if (generation != _generation) return;
        if (page.items.isNotEmpty) {
          _accept(page, more: false, requested: page.page);
          if (page.fresh && page.warning.isEmpty) {
            _loading = false;
            _notify();
            return;
          }
          _notify();
        }
      } catch (_) {}
    }
    if (generation != _generation) return;
    await _fetch(generation, page: 1, force: force, more: false);
  }

  void cancelPending() {
    if (_disposed || (!_loading && !_loadingMore)) return;
    _generation++;
    _loading = _loadingMore = false;
    _notify();
  }

  Future<void> loadMore() async {
    if (_disposed || _loading || _loadingMore || !_hasMore) return;
    final generation = ++_generation;
    _loadingMore = true;
    _failure = null;
    _warning = '';
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  void update(Drama drama) {
    if (!_items.any((item) => item.id == drama.id)) return;
    _items = [
      for (final item in _items) item.id == drama.id ? item.merge(drama) : item,
    ];
    _hasEntryLayouts = _items.any((item) => item.layout.isNotEmpty);
    _notify();
  }

  Future<void> _fetch(
    int generation, {
    required int page,
    required bool force,
    required bool more,
  }) async {
    try {
      final result = await load(page, force);
      if (generation != _generation) return;
      _accept(result, more: more, requested: page);
    } catch (error) {
      if (generation != _generation) return;
      if (!more && _items.isEmpty && onFirstPageError != null) {
        try {
          await onFirstPageError!(this, error);
        } catch (_) {}
        if (generation != _generation) return;
      }
      if (!more) _hasMore = false;
      _warning = '';
      _failure = error;
    }
    _loading = _loadingMore = false;
    _notify();
  }

  void _accept(CatalogPage page, {required bool more, required int requested}) {
    if (cumulative || !more) {
      _items = page.items;
    } else {
      final known = {for (final item in _items) item.id};
      _items = [
        ..._items,
        for (final item in page.items)
          if (known.add(item.id)) item,
      ];
    }
    _hasEntryLayouts = _items.any((item) => item.layout.isNotEmpty);
    final failed = page.warning.isNotEmpty;
    _next = failed ? requested : page.page + 1;
    _hasMore = page.hasMore || failed;
    _warning = page.warning;
    _note = page.note;
    if (!more || page.layout.isNotEmpty) _layout = page.layout;
    if (!more || page.categoryMeta != null) _categoryMeta = page.categoryMeta;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
