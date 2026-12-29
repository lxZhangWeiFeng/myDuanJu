import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';

final _pendingFollows = Expando<Set<(int, String)>>();

bool _allowed(LocalStore store, Drama drama, int epoch) =>
    store.profileEpoch == epoch &&
    !store.locked &&
    store.allowsSource(drama.source);

class FollowChange {
  FollowChange._(
    this._store,
    this.drama,
    this.wasFollowing,
    this._state,
    this._epoch,
  );

  final LocalStore _store;
  final Drama drama;
  final bool wasFollowing;
  final FollowState? _state;
  final int _epoch;
  bool _undone = false;

  Future<bool> undo() async {
    if (_undone ||
        !_allowed(_store, drama, _epoch) ||
        _store.isFavorite(drama.id) == wasFollowing) {
      return false;
    }
    final pending = _pendingFollows[_store] ??= <(int, String)>{};
    final key = (_epoch, drama.id);
    if (!pending.add(key)) return false;
    _undone = true;
    try {
      if (wasFollowing) {
        await _store.restoreFavorite(drama, _state);
      } else {
        await _store.setFavorite(drama, following: false);
      }
      return _allowed(_store, drama, _epoch);
    } finally {
      pending.remove(key);
    }
  }
}

Future<FollowChange?> changeFollow(LocalStore store, Drama drama) async {
  final epoch = store.profileEpoch;
  if (!_allowed(store, drama, epoch)) return null;
  final pending = _pendingFollows[store] ??= <(int, String)>{};
  final key = (epoch, drama.id);
  if (!pending.add(key)) return null;
  final followed = store.isFavorite(drama.id);
  final original = followed
      ? store.favorites.firstWhere((item) => item.id == drama.id)
      : drama;
  final state = store.following(drama.id);
  try {
    await store.setFavorite(drama, following: !followed);
    if (!_allowed(store, drama, epoch)) return null;
    return FollowChange._(store, original, followed, state, epoch);
  } finally {
    pending.remove(key);
  }
}
