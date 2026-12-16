import 'models.dart';

enum PlaybackRecoveryAction { alternative, refresh, stop }

class PlaybackRecovery {
  static const maxAttempts = 3;
  int _attempts = 0;
  bool _refreshed = false;

  void reset() {
    _attempts = 0;
    _refreshed = false;
  }

  PlaybackRecoveryAction next(PlaybackPlan plan) {
    if (_attempts >= maxAttempts) {
      return PlaybackRecoveryAction.stop;
    }
    if (plan.hasAlternative) {
      _attempts++;
      return PlaybackRecoveryAction.alternative;
    }
    if (!_refreshed) {
      _attempts++;
      _refreshed = true;
      return PlaybackRecoveryAction.refresh;
    }
    return PlaybackRecoveryAction.stop;
  }
}

class PlaybackHealth {
  static const startupStallTimeout = Duration(seconds: 8);
  static const stallTimeout = Duration(seconds: 20);
  Duration? _position;
  DateTime? _lastProgress;
  bool? _startup;

  void reset() {
    _position = null;
    _lastProgress = null;
    _startup = null;
  }

  bool stalled({
    required Duration position,
    required bool playing,
    required bool foreground,
    required DateTime now,
    bool startup = false,
  }) {
    if (!playing ||
        !foreground ||
        position != _position ||
        startup != _startup) {
      _position = position;
      _lastProgress = now;
      _startup = startup;
      return false;
    }
    _lastProgress ??= now;
    return now.difference(_lastProgress!) >=
        (startup ? startupStallTimeout : stallTimeout);
  }
}
