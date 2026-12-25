import 'dart:async';

class DownloadBackgroundLease {
  DownloadBackgroundLease({
    required this.begin,
    required this.end,
    required this.hasWork,
    required this.pause,
    required this.cancelMedia,
    this.pollInterval = const Duration(seconds: 2),
    this.idlePollLimit = 5,
  });

  final Future<bool> Function() begin;
  final Future<void> Function() end;
  final Future<bool> Function() hasWork;
  final Future<void> Function() pause;
  final Future<void> Function() cancelMedia;
  final Duration pollInterval;
  final int idlePollLimit;
  Timer? _timer;
  Future<bool>? _starting;
  Future<void>? _expiration;
  bool _held = false;
  bool _polling = false;
  bool _disposed = false;
  int _idle = 0;

  bool get held => _held;

  Future<bool> start() async {
    if (_disposed) return false;
    if (_expiration case final expiration?) await expiration;
    if (_held) return true;
    return _starting ??= _start();
  }

  Future<bool> _start() async {
    try {
      _held = await begin();
      if (_disposed) {
        await stop();
        return false;
      }
      if (_held) {
        _idle = 0;
        _timer ??= Timer.periodic(pollInterval, (_) => unawaited(poll()));
      }
      return _held;
    } finally {
      _starting = null;
    }
  }

  Future<void> poll() async {
    if (!_held || _polling || _disposed || _expiration != null) return;
    _polling = true;
    try {
      if (await hasWork()) {
        _idle = 0;
      } else if (++_idle >= idlePollLimit) {
        await stop();
      }
    } catch (_) {
    } finally {
      _polling = false;
    }
  }

  Future<void> expire() => _expiration ??= _expire();

  Future<void> _expire() async {
    _timer?.cancel();
    _timer = null;
    try {
      await Future.wait([
        pause().timeout(const Duration(seconds: 2)).catchError((Object _) {}),
        cancelMedia()
            .timeout(const Duration(seconds: 2))
            .catchError((Object _) {}),
      ]);
    } finally {
      await stop();
      _expiration = null;
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    if (!_held) return;
    _held = false;
    await end();
  }

  Future<void> dispose() async {
    _disposed = true;
    if (_starting case final starting?) await starting;
    await stop();
  }
}
