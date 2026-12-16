import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';

class CoverRequest {
  CoverRequest._(this._start);
  final Future<CoverAsset> Function() _start;
  final _result = Completer<CoverAsset>();
  Timer? _delay;
  bool _cancelled = false;

  Future<CoverAsset> get asset => _result.future;

  void cancel() {
    if (_cancelled || _result.isCompleted) return;
    _cancelled = true;
    _delay?.cancel();
    CoverLoader._waiting.remove(this);
  }

  void _run() {
    CoverLoader._running++;
    Future.sync(
      _start,
    ).then(_result.complete, onError: _result.completeError).whenComplete(() {
      CoverLoader._running--;
      CoverLoader._drain();
    });
  }
}

abstract final class CoverLoader {
  static const _limit = 6;
  static const _delay = Duration(milliseconds: 150);
  static final _waiting = <CoverRequest>[];
  static var _running = 0;

  static Future<CoverAsset>? cached(AppRepository repository, Drama drama) =>
      repository.coverCached(drama) ? repository.cover(drama) : null;

  static CoverRequest request(
    AppRepository repository,
    Drama drama, {
    bool defer = false,
  }) {
    final request = CoverRequest._(() => repository.cover(drama));
    void enqueue() {
      if (request._cancelled) return;
      _waiting.add(request);
      _drain();
    }

    if (defer) {
      request._delay = Timer(_delay, enqueue);
    } else {
      enqueue();
    }
    return request;
  }

  static void _drain() {
    while (_running < _limit && _waiting.isNotEmpty) {
      _waiting.removeLast()._run();
    }
  }
}
