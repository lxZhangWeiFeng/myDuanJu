import 'package:flutter/foundation.dart';

import 'models.dart';

typedef PageLoader = Future<CatalogPage> Function(int page, bool force);

class DramaFeed extends ChangeNotifier {
  DramaFeed({required this.load, this.cached, this.cumulative = false});
  final PageLoader load;
  final Future<CatalogPage> Function()? cached;
  final bool cumulative;

  List<Drama> _items = const [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  String _warning = '';
  int _next = 1;
  int _generation = 0;
  bool _disposed = false;

  List<Drama> get items => _items;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  String get error => _error;
  String get warning => _warning;
  bool get canLoadMore =>
      !_disposed && _hasMore && !_loading && !_loadingMore && _error.isEmpty;

  Future<void> reload({bool force = false}) async {
    if (_disposed) return;
    final generation = ++_generation;
    _loading = true;
    _loadingMore = false;
    _error = _warning = '';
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
    _error = _warning = '';
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  void update(Drama drama) {
    if (!_items.any((item) => item.id == drama.id)) return;
    _items = [
      for (final item in _items) item.id == drama.id ? item.merge(drama) : item,
    ];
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
      if (!more) _hasMore = false;
      _warning = '';
      _error = error.toString();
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
    final failed = page.warning.isNotEmpty;
    _next = failed ? requested : page.page + 1;
    _hasMore = page.hasMore || failed;
    _error = _warning = page.warning;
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
