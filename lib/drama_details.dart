import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';

const episodeGroupSize = 30;

class DramaDetails extends ChangeNotifier {
  DramaDetails(this.repository, this.store, Drama drama)
    : _drama = repository.catalogUpdates.current(drama),
      _epoch = store.profileEpoch {
    _storeChanges.addListener(_onStoreChanged);
    load();
  }

  static int _requestScopeSequence = 0;
  final String _requestScope = '${++_requestScopeSequence}';
  final AppRepository repository;
  final LocalStore store;
  final int _epoch;
  late final _storeChanges = Listenable.merge([
    store.sessionListenable,
    store.historyListenable,
    store.followListenable,
    store.sourceListenable,
  ]);
  Drama _drama;
  List<Episode> _episodes = const [];
  final _episodeIndices = <int, int>{};
  bool _namedEpisodes = false;
  bool _hasNamedEpisodeTitles = false;
  List<DramaSeason> _seasons = const [];
  String _warning = '';
  String? _error;
  String _errorCode = '';
  bool _loading = false;
  int _group = 0;
  int _generation = 0;
  bool _disposed = false;

  Drama get drama => _drama;
  List<Episode> get episodes => _episodes;
  bool get namedEpisodes => _namedEpisodes;
  bool get hasNamedEpisodeTitles => _hasNamedEpisodeTitles;
  List<DramaSeason> get seasons => _seasons;
  String get warning => _warning;
  String? get error => _error;
  String get errorCode => _errorCode;
  bool get loading => _loading;
  bool get allowed =>
      store.profileEpoch == _epoch && store.allowsSource(_drama.source);
  WatchEntry? get watch => allowed ? store.watched(_drama.id) : null;
  int get resumeIndex => resumeEpisodeIndex(_episodes, watch);
  int? get currentIndex => _episodeIndices[watch?.episode];

  int get groupCount => (_episodes.length / episodeGroupSize).ceil();
  int get group => _group;
  List<Episode> get groupEpisodes => episodesIn(_group);

  int groupAt(int page, {required bool reversed}) =>
      reversed ? groupCount - 1 - page : page;

  int pageOf(int group, {required bool reversed}) =>
      groupAt(group, reversed: reversed);

  List<int> episodeIndicesIn(int group, {bool reversed = false}) {
    if (group < 0 || group >= groupCount) return const [];
    final start = group * episodeGroupSize;
    final count = (_episodes.length - start).clamp(0, episodeGroupSize);
    return List.generate(
      count,
      (offset) => start + (reversed ? count - 1 - offset : offset),
      growable: false,
    );
  }

  List<Episode> episodesIn(int group) => [
    for (final index in episodeIndicesIn(group)) _episodes[index],
  ];

  String groupLabel(int group) {
    final start = group * episodeGroupSize;
    final end = (start + episodeGroupSize).clamp(0, _episodes.length) - 1;
    return '${_episodes[start].number}-${_episodes[end].number}';
  }

  void selectGroup(int group) {
    if (group == _group || group < 0 || group >= groupCount) return;
    _group = group;
    _notify();
  }

  Future<void> load({bool force = false}) async {
    if (!allowed) return;
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _errorCode = '';
    _notify();
    try {
      final detail = await repository.detail(
        _drama,
        force: force,
        scope: _requestScope,
      );
      if (!_current(generation)) return;
      _drama = repository.catalogUpdates.current(_drama).merge(detail.drama);
      _setEpisodes(detail.episodes);
      _warning = detail.warning;
      _group = groupCount == 0 ? 0 : resumeIndex ~/ episodeGroupSize;
      _loading = false;
      _notify();
      if (force || !_seasons.any((season) => season.drama.id == _drama.id)) {
        unawaited(_loadSeasons(generation, force: force));
      }
      repository.catalogUpdates.publish(_drama, retryCover: true);
      unawaited(store.refreshDrama(_drama).catchError((Object _) {}));
      unawaited(_supplement(generation));
    } catch (error) {
      if (!_current(generation)) return;
      _error = error is AppFailure ? error.message : error.toString();
      _errorCode = error is AppFailure ? error.code : '';
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
    }
  }

  void _setEpisodes(List<Episode> episodes) {
    _episodes = episodes;
    _episodeIndices.clear();
    for (var index = 0; index < episodes.length; index++) {
      _episodeIndices.putIfAbsent(episodes[index].number, () => index);
    }
    _namedEpisodes = episodesNamed(episodes);
    _hasNamedEpisodeTitles = episodes.any(
      (episode) => episode.named || episode.audio,
    );
  }

  Future<void> _loadSeasons(int generation, {bool force = false}) async {
    try {
      final seasons = await repository.seasons(
        _drama,
        force: force,
        scope: _requestScope,
      );
      if (!_current(generation)) return;
      _seasons = seasons;
      _notify();
      _seedFollowSeasons();
    } catch (_) {}
  }

  void _seedFollowSeasons() {
    if (_seasons.isEmpty || !allowed) return;
    final catalog = catalogFromDramaSeasons(_seasons);
    final targets = <String, List<DramaSeason>>{};
    for (final season in _seasons) {
      final id = season.drama.id;
      if (!store.isFavorite(id)) continue;
      final state = store.following(id);
      if (state == null) continue;
      if (!state.seasonsSeeded ||
          !state.seasonsCataloged ||
          !sameSeriesCatalog(state.seriesCatalog, catalog)) {
        targets[id] = _seasons;
      }
    }
    if (targets.isEmpty) return;
    unawaited(
      store
          .observeFollowSeasonsBatch(targets, baseline: true)
          .catchError((Object _) {}),
    );
  }

  void _onStoreChanged() {
    _seedFollowSeasons();
    _notify();
  }

  Future<void> selectSeason(DramaSeason season) async {
    if (!allowed || season.drama.id == _drama.id) return;
    unawaited(repository.cancelDetail(scope: _requestScope));
    _drama = repository.catalogUpdates.current(season.drama);
    _setEpisodes(const []);
    _warning = '';
    _group = 0;
    _notify();
    await load();
  }

  Future<void> _supplement(int generation) async {
    try {
      final fresh = await repository.supplementMetadata(_drama);
      if (fresh == null || !_current(generation)) return;
      _drama = _drama.merge(fresh);
      _notify();
      repository.catalogUpdates.publish(_drama);
      await store.refreshDrama(_drama);
    } catch (_) {}
  }

  bool _current(int generation) =>
      !_disposed && generation == _generation && allowed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(repository.cancelDetail(scope: _requestScope));
    _storeChanges.removeListener(_onStoreChanged);
    super.dispose();
  }
}
