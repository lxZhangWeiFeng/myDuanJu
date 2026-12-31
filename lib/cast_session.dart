import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app_device.dart';
import 'app_language.dart';
import 'core_bridge.dart';
import 'local_store.dart';
import 'media_controls.dart';
import 'models.dart';
import 'playback_preferences.dart';

class CastSessionController extends ChangeNotifier with WidgetsBindingObserver {
  CastSessionController({
    DateTime Function()? now,
    Duration pollInterval = const Duration(seconds: 1),
  }) : _now = now ?? DateTime.now,
       _pollInterval = pollInterval {
    if (pollInterval <= Duration.zero) {
      throw ArgumentError.value(pollInterval, 'pollInterval');
    }
  }

  final DateTime Function() _now;
  final Duration _pollInterval;
  AppRepository? _repository;
  LocalStore? _store;
  DramaDetail? _detail;
  CastDevice? _device;
  int? _profileEpoch;
  bool _incognito = false;
  int _index = 0;
  int _syncedIndex = 0;
  int _quality = 0;
  List<int> _qualities = const [];
  int _routeIndex = 0;
  int _routeCount = 1;
  String _relayMode = 'auto';
  String _activeMode = 'relay';
  bool _vpnWarning = false;
  String _state = 'stopped';
  String? _error;
  double _position = 0;
  double _syncedPosition = 0;
  double _duration = 0;
  bool _busy = false;
  bool _started = false;
  bool _leaving = false;
  bool _canVolume = false;
  int _volume = 0;
  bool _volumeKnown = false;
  bool _muted = false;
  bool _minimized = false;
  bool _sleepAtEpisodeEnd = false;
  bool _batteryOptimizationIgnored = true;
  bool _notificationPrompted = false;
  bool _checkingNotification = false;
  bool _observing = false;
  bool _disposed = false;
  bool _played = false;
  bool _completed = false;
  bool _progressKnown = false;
  bool _userPaused = false;
  bool _remotePaused = false;
  bool _reloadOnResume = false;
  Object? _pollToken;
  int _startVersion = 0;
  int _playVersion = 0;
  int _trackGeneration = 0;
  int _seekEpoch = 0;
  int _ticks = 0;
  int _failures = 0;
  int _directStoppedPolls = 0;
  Timer? _timer;
  Timer? _volumeTimer;
  int? _pendingVolume;
  int _volumeWrites = 0;
  int _muteWrites = 0;
  int _pauseWrites = 0;
  double? _seekGuardPosition;
  DateTime? _seekGuardUntil;
  double? _pendingIntroSeek;
  double? _tailPosition;
  DateTime? _tailStillSince;
  DateTime? _directStartedAt;
  DateTime? _lastRecoveryAt;
  final _recoveredEpisodes = <int>{};
  final _directFallbackEpisodes = <int>{};
  final _unsupportedNextDevices = <String>{};
  final _knownDurations = <int, double>{};
  (int, int)? _nextAttempt;
  int? _nextIndex;
  int? _queuedNextIndex;
  String? _nextMode;
  void Function(int index, double position)? _onSessionEnded;
  Future<void> _pending = Future.value();
  Future<({int index, double position})>? _stopping;

  AppRepository get repository => _repository!;
  LocalStore get store => _store!;
  DramaDetail get detail => _detail!;
  CastDevice get device => _device!;
  bool get incognito => _incognito;
  int get index => _index;
  int get quality => _quality;
  List<int> get qualities => _qualities;
  int get routeIndex => _routeIndex;
  int get routeCount => _routeCount;
  String get relayMode => _relayMode;
  String get activeMode => _activeMode;
  bool get vpnWarning => _vpnWarning;
  String get state => _state;
  String? get error => _error;
  double get position => _position;
  double get duration => _duration;
  bool get busy => _busy;
  bool get started => _started;
  bool get leaving => _leaving;
  bool get canVolume => _canVolume;
  int get volume => _volume;
  bool get volumeKnown => _volumeKnown;
  bool get muted => _muted;
  bool get minimized => _minimized;
  bool get sleepAtEpisodeEnd => _sleepAtEpisodeEnd;
  bool get batteryOptimizationIgnored => _batteryOptimizationIgnored;
  bool get active => !_disposed && _detail != null;
  bool get showMiniBar => active && _minimized && !_leaving;
  Episode get currentEpisode => detail.episodes[_index];
  double get syncedPosition => _syncedPosition;
  int get syncedIndex => _syncedIndex;
  bool get hasNext => active && _index + 1 < detail.episodes.length;
  bool get hasPrevious => active && _index > 0;
  bool get completed => _completed;
  bool get _paused =>
      !_busy &&
      _started &&
      (_userPaused || _remotePaused || _state == 'paused');

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _usable =>
      active &&
      !_leaving &&
      !store.locked &&
      store.profileEpoch == _profileEpoch;
  bool _current(int version) => _usable && version == _playVersion;

  Future<void> start({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required CastDevice device,
    bool incognito = false,
    int index = 0,
    double position = 0,
    double duration = 0,
    int quality = 0,
    List<int> qualities = const [],
    int routeIndex = 0,
    int routeCount = 1,
    String? relayMode,
    bool sleepAtEpisodeEnd = false,
    void Function(int index, double position)? onEnded,
  }) async {
    RangeError.checkValidIndex(index, detail.episodes, 'index');
    if (store.locked) throw StateError(tr('请先解锁当前用户'));
    final request = ++_startVersion;
    final profileEpoch = store.profileEpoch;
    await _stopSession();
    if (_disposed ||
        request != _startVersion ||
        store.locked ||
        store.profileEpoch != profileEpoch) {
      return;
    }
    _repository = repository;
    _store = store;
    _detail = DramaDetail(
      detail.drama,
      List.unmodifiable(detail.episodes),
      warning: detail.warning,
      seasons: List.unmodifiable(detail.seasons),
    );
    _device = device;
    _profileEpoch = store.profileEpoch;
    _incognito = incognito || store.isIncognito(detail.drama.source);
    _index = index;
    _syncedIndex = index;
    _quality = quality;
    _qualities = List.unmodifiable(qualities);
    _routeCount = routeCount < 1 ? 1 : routeCount;
    _routeIndex = routeIndex.clamp(0, _routeCount - 1);
    _relayMode = _validMode(relayMode) ? relayMode! : store.castRelayMode;
    _activeMode = _relayMode == 'direct' ? 'direct' : 'relay';
    _sleepAtEpisodeEnd = sleepAtEpisodeEnd;
    _onSessionEnded = onEnded;
    _minimized = false;
    _leaving = false;
    if (duration.isFinite && duration > 0) _knownDurations[index] = duration;
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
    store.sessionListenable.addListener(_environmentChanged);
    store.preferencesListenable.addListener(_preferencesChanged);
    _timer = Timer.periodic(_pollInterval, (_) => unawaited(poll()));
    unawaited(store.rememberCastDevice(device).catchError((Object _) {}));
    unawaited(refreshBatteryOptimization());
    unawaited(_prepareNotificationPermission());
    await playEpisode(index, position: position, force: true);
  }

  static bool _validMode(String? mode) =>
      const {'auto', 'relay', 'direct'}.contains(mode);

  Future<void> refreshBatteryOptimization() async {
    if (!_usable) return;
    final session = _startVersion;
    final ignored =
        !_android || await AppDevice.isIgnoringBatteryOptimizations();
    if (!_usable || session != _startVersion) return;
    if (_batteryOptimizationIgnored != ignored) {
      _batteryOptimizationIgnored = ignored;
      _notify();
    }
  }

  Future<void> _prepareNotificationPermission() async {
    if (!_android || _checkingNotification || _notificationPrompted) return;
    _checkingNotification = true;
    final session = _startVersion;
    try {
      final granted = await AppDevice.hasNotificationPermission();
      if (!granted &&
          _usable &&
          session == _startVersion &&
          !_notificationPrompted) {
        _notificationPrompted = true;
        await AppDevice.requestNotificationPermission();
      }
    } finally {
      _checkingNotification = false;
      if (_usable && session != _startVersion && !_notificationPrompted) {
        unawaited(_prepareNotificationPermission());
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_usable) return;
    unawaited(refreshBatteryOptimization());
    unawaited(poll());
  }

  void syncEnvironment({
    required bool locked,
    required bool television,
    required int? profileEpoch,
  }) {
    if (!active || _leaving) return;
    if (locked || television || profileEpoch != _profileEpoch || !_usable) {
      unawaited(stop());
    }
  }

  void _environmentChanged() {
    if (active && !_leaving && !_usable) unawaited(stop());
  }

  void _preferencesChanged() {
    if (!_usable) return;
    if (_nextIndex != null && (_nextIndex != _targetIndex || _skipsOutro)) {
      if (_paused) {
        _clearNext();
        _reloadOnResume = true;
        _emit();
      } else {
        unawaited(playEpisode(_index, position: _syncedPosition, force: true));
      }
    } else {
      _emit();
    }
  }

  SkipRule _skipRule(int index) {
    final episode = detail.episodes[index];
    final rules = store.playbackPreferences.skipRules;
    final episodeKey = jsonEncode([
      detail.drama.source,
      detail.drama.id,
      episode.id.isEmpty ? episode.number : episode.id,
    ]);
    final seriesKey = jsonEncode([detail.drama.source, detail.drama.id]);
    final saved = rules[episodeKey] ?? rules[seriesKey];
    if (saved != null) return saved;
    if (episode.audio) return const SkipRule();
    int seconds(Object? value) =>
        value is int && value > 0 && value <= 180 ? value : 0;
    return SkipRule(
      introSeconds: seconds(episode.raw['introSeconds']),
      outroSeconds: seconds(episode.raw['outroSeconds']),
    );
  }

  bool get _skipsOutro =>
      store.playbackPreferences.autoSkip && _skipRule(_index).outroSeconds > 0;

  int? get _targetIndex {
    if (_sleepAtEpisodeEnd) return null;
    final preferences = store.playbackPreferences;
    if (preferences.loop == PlaybackLoop.episode) return _index;
    return preferences.autoAdvance && hasNext ? _index + 1 : null;
  }

  double _durationFor(int index) {
    final known = _knownDurations[index];
    if (known != null) return known;
    final raw = detail.episodes[index].raw['durationMs'];
    return raw is num && raw.isFinite && raw > 0 ? raw / 1000 : 0;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final task = _pending.then((_) => action());
    _pending = task.catchError((Object _) {});
    return task;
  }

  Future<void> playEpisode(
    int index, {
    double position = 0,
    bool force = false,
  }) => _playEpisode(index, position: position, force: force);

  Future<void> retry() => playEpisode(
    _index,
    position: _completed ? 0 : _syncedPosition,
    force: true,
  );

  Future<void> _playEpisode(
    int index, {
    double position = 0,
    bool force = false,
    bool recovering = false,
    bool stopPreviousDevice = false,
    bool forceRelay = false,
  }) async {
    if (!_usable || (_busy && !force)) return;
    RangeError.checkValidIndex(index, detail.episodes, 'index');
    unawaited(_saveHistory());
    final version = ++_playVersion;
    final wasPlayed = recovering && _played;
    final knownProgress = _index == index && _progressKnown;
    final intro = store.playbackPreferences.autoSkip
        ? _skipRule(index).introSeconds
        : 0;
    final start = position.isFinite && position > 0
        ? position
        : intro.toDouble();
    _index = index;
    _syncedIndex = index;
    _position = start;
    _syncedPosition = start;
    _duration = _durationFor(index);
    _busy = true;
    _started = false;
    _played = wasPlayed;
    _completed = false;
    _progressKnown = knownProgress;
    _userPaused = false;
    _remotePaused = false;
    _reloadOnResume = false;
    _pollToken = null;
    _state = 'loading';
    _error = null;
    _canVolume = this.device.hasVolume;
    _volumeKnown = false;
    _muted = false;
    _trackGeneration = 1;
    _ticks = 0;
    _failures = 0;
    _directStoppedPolls = 0;
    _directStartedAt = null;
    _pendingIntroSeek = null;
    _seekEpoch++;
    _clearNext();
    _clearTail();
    _clearSeekGuard();
    if (start > 0) _guardSeek(start);
    _volumeTimer?.cancel();
    _pendingVolume = null;
    _volumeWrites = 0;
    _muteWrites = 0;
    _pauseWrites = 0;
    final repository = this.repository;
    final device = this.device;
    final drama = detail.drama;
    final episode = currentEpisode;
    final quality = _quality;
    final route = _routeIndex;
    final relayMode = forceRelay ? 'relay' : _relayMode;
    final durationMs = (_duration * 1000).round();
    _emit();
    try {
      await _enqueue(() async {
        if (!_current(version)) return;
        if (stopPreviousDevice) {
          await repository.castControl('stop').catchError((Object _) {});
          if (!_current(version)) return;
        }
        final result = await repository.castPlay(
          device,
          drama,
          episode,
          quality: quality,
          position: start,
          routeIndex: route,
          relayMode: relayMode,
          cover: drama.cover,
          durationMs: durationMs,
        );
        if (!_current(version)) return;
        _started = true;
        _activeMode = result.mode == 'direct' ? 'direct' : 'relay';
        _vpnWarning = result.vpnWarning;
        _directStartedAt = _activeMode == 'direct' ? _now() : null;
        if (start > 0) _guardSeek(start);
      });
    } catch (error) {
      if (_current(version)) _error = '$error';
    } finally {
      if (_current(version)) {
        _busy = false;
        _emit();
      }
    }
  }

  Future<void> setPlaying(bool playing) async {
    if (!_usable || _busy) return;
    if (!_started) {
      if (playing) await retry();
      return;
    }
    if (playing && _reloadOnResume) {
      _reloadOnResume = false;
      await playEpisode(_index, position: _syncedPosition, force: true);
      return;
    }
    final version = _playVersion;
    _userPaused = !playing;
    _remotePaused = !playing;
    _state = playing ? 'playing' : 'paused';
    _seekEpoch++;
    _clearTail();
    if (!playing) _pauseWrites++;
    _emit();
    try {
      await _control(playing ? 'resume' : 'pause');
    } finally {
      if (!playing && _current(version) && _pauseWrites > 0) {
        _pauseWrites--;
      }
    }
  }

  Future<void> togglePlaying() => setPlaying(_state != 'playing');

  Future<void> seekTo(double position) async {
    if (!_usable || !_started || _busy || !position.isFinite) return;
    final target = _duration > 0
        ? position.clamp(0.0, _duration)
        : position.clamp(0.0, double.maxFinite);
    _seekEpoch++;
    _pendingIntroSeek = null;
    _position = target;
    _syncedPosition = target;
    _syncedIndex = _index;
    _progressKnown = target > 0;
    _guardSeek(target);
    _clearTail();
    _emit();
    await _control('seek', position: target);
  }

  bool get _seekGuarded =>
      _seekGuardPosition != null &&
      _seekGuardUntil != null &&
      _now().isBefore(_seekGuardUntil!);

  void _guardSeek(double position) {
    _seekGuardPosition = position;
    _seekGuardUntil = _now().add(const Duration(seconds: 3));
  }

  void _clearSeekGuard() {
    _seekGuardPosition = null;
    _seekGuardUntil = null;
  }

  bool _acceptPosition(double position) {
    if (!position.isFinite || position < 0) return false;
    if (_seekGuarded && (position - _seekGuardPosition!).abs() > 3) {
      return false;
    }
    _clearSeekGuard();
    return true;
  }

  Future<void> poll() async {
    if (!_usable || !_started || _busy || _pollToken != null) return;
    final token = Object();
    _pollToken = token;
    final version = _playVersion;
    final seekEpoch = _seekEpoch;
    try {
      final status = await repository.castStatus();
      if (!_current(version) || _busy) return;
      final nextTarget = _nextIndex ?? _queuedNextIndex;
      final advanced =
          nextTarget != null &&
          (status.advancedToNext ||
              status.trackGeneration > 0 &&
                  status.trackGeneration > _trackGeneration);
      if (advanced) {
        _failures = 0;
        _error = null;
        _activeMode = status.mode == 'direct' ? 'direct' : 'relay';
        _vpnWarning = status.vpnWarning;
        await _advanceSeamlessly(status, nextTarget);
        return;
      }
      if (seekEpoch != _seekEpoch) return;
      _failures = 0;
      _error = null;
      _activeMode = status.mode == 'direct' ? 'direct' : 'relay';
      _vpnWarning = status.vpnWarning;
      final playing = status.state == 'playing';
      if (playing) {
        _played = true;
        _directStoppedPolls = 0;
        _remotePaused = false;
        if (_pauseWrites == 0) _userPaused = false;
      } else if (status.state == 'paused') {
        _remotePaused = true;
      }
      var acceptedPosition = false;
      if (status.relTimeValid &&
          (playing || status.state == 'paused' || status.position > 0) &&
          _acceptPosition(status.position)) {
        _position = status.position;
        _syncedPosition = status.position;
        _syncedIndex = _index;
        _progressKnown = _progressKnown || _position > 0;
        acceptedPosition = true;
      }
      if (status.duration.isFinite && status.duration > 0) {
        _duration = status.duration;
        _knownDurations[_index] = _duration;
      }
      if (playing && _pendingIntroSeek != null) {
        final intro = _pendingIntroSeek!;
        _pendingIntroSeek = null;
        if (_duration <= 0 || _duration > intro + 5) {
          unawaited(seekTo(intro));
        }
      }
      _canVolume = status.canVolume;
      if (_canVolume) {
        if (status.volumeKnown &&
            _pendingVolume == null &&
            _volumeWrites == 0) {
          _volume = status.volume.clamp(0, 100);
          _volumeKnown = true;
        }
        if (status.mutedKnown && _muteWrites == 0) _muted = status.muted;
      } else {
        _volumeKnown = false;
      }
      final seekingAway =
          _seekGuarded &&
          (_duration <= 0 || _seekGuardPosition! < _duration - 5);
      final nearEnd = _duration > 0 && _position >= _duration - 5;
      final frozenAtEnd = _tailEnded(
        playing && acceptedPosition && !seekingAway,
      );
      final outro = _skipRule(_index).outroSeconds;
      final skippedOutro =
          playing &&
          _skipsOutro &&
          _duration > outro + 5 &&
          _position >= _duration - outro &&
          !seekingAway;
      final noMedia = status.transportState == 'NO_MEDIA_PRESENT';
      if (!_played &&
          !_userPaused &&
          !_remotePaused &&
          !seekingAway &&
          _activeMode == 'direct') {
        if (status.state == 'stopped' || noMedia) {
          _directStoppedPolls++;
        } else {
          _directStoppedPolls = 0;
        }
        final timedOut =
            _directStartedAt != null &&
            _now().difference(_directStartedAt!) >= const Duration(seconds: 8);
        if (_directStoppedPolls >= 2 || timedOut) {
          if (_relayMode == 'auto' &&
              !_directFallbackEpisodes.contains(_index)) {
            _directFallbackEpisodes.add(_index);
            await _playEpisode(
              _index,
              position: _syncedPosition,
              force: true,
              forceRelay: true,
            );
            return;
          }
          if (_directStoppedPolls >= 2) {
            _state = status.state;
            _error = tr('投屏连接已中断，请重试');
            _emit();
            return;
          }
        }
      }
      final ended =
          _played &&
          !_userPaused &&
          !_remotePaused &&
          !seekingAway &&
          (status.state == 'stopped' && nearEnd ||
              noMedia && (nearEnd || _duration <= 0) ||
              frozenAtEnd ||
              skippedOutro);
      _state = status.state;
      if (ended) {
        await _finishEpisode(stopTransport: skippedOutro || frozenAtEnd);
        return;
      }
      if ((status.state == 'stopped' || noMedia) &&
          _played &&
          !_userPaused &&
          !_remotePaused &&
          !seekingAway) {
        await _recover(tr('投屏连接已中断，请重试'));
        return;
      }
      if (++_ticks % 5 == 0) unawaited(_saveHistory());
      _emit();
      _maybeSetNext();
    } catch (error) {
      if (!_current(version) || _busy || seekEpoch != _seekEpoch) return;
      if (++_failures >= 3) await _recover('$error');
    } finally {
      if (identical(_pollToken, token)) _pollToken = null;
    }
  }

  bool _tailEnded(bool playing) {
    if (!playing ||
        _userPaused ||
        _duration <= 0 ||
        _position < _duration - 6) {
      _clearTail();
      return false;
    }
    if (_tailPosition != _position) {
      _tailPosition = _position;
      _tailStillSince = _now();
      return false;
    }
    return _tailStillSince != null &&
        _now().difference(_tailStillSince!) >= const Duration(seconds: 3);
  }

  void _clearTail() {
    _tailPosition = null;
    _tailStillSince = null;
  }

  void _clearNext() {
    _nextAttempt = null;
    _nextIndex = null;
    _queuedNextIndex = null;
    _nextMode = null;
  }

  void _maybeSetNext() {
    if (!_usable) return;
    final target = _targetIndex;
    if (!_started ||
        _busy ||
        _state != 'playing' ||
        _skipsOutro ||
        _sleepAtEpisodeEnd ||
        _duration <= 20 ||
        _duration - _position > 20 ||
        target == null ||
        target == _index && _activeMode == 'direct' ||
        _unsupportedNextDevices.contains(this.device.id)) {
      return;
    }
    final version = _playVersion;
    final attempt = (version, target);
    if (_nextAttempt == attempt) return;
    _nextAttempt = attempt;
    _nextIndex = target;
    _queuedNextIndex = target;
    final repository = this.repository;
    final device = this.device;
    final drama = detail.drama;
    final episode = detail.episodes[target];
    final quality = _quality;
    final route = _routeIndex;
    final mode = _relayMode;
    final durationMs = (_durationFor(target) * 1000).round();
    unawaited(
      _enqueue(() async {
        if (!_current(version) || _nextAttempt != attempt) return;
        final result = await repository.castSetNext(
          device,
          drama,
          episode,
          quality: quality,
          routeIndex: route,
          relayMode: mode,
          cover: drama.cover,
          durationMs: durationMs,
        );
        if (!_current(version) || _nextAttempt != attempt) return;
        if (!result.supported) {
          if (target != _index) _unsupportedNextDevices.add(device.id);
          _nextIndex = null;
          _queuedNextIndex = null;
        } else {
          _nextMode = result.mode;
        }
      }).catchError((Object _) {
        if (_current(version) && _nextAttempt == attempt) _nextIndex = null;
      }),
    );
  }

  Future<void> _advanceSeamlessly(CastStatus status, int target) async {
    final saving = _saveHistory(completed: true, quiet: false);
    final mode = _nextMode;
    _playVersion++;
    _trackGeneration = status.trackGeneration > _trackGeneration
        ? status.trackGeneration
        : _trackGeneration + 1;
    _seekEpoch++;
    _index = target;
    _syncedIndex = target;
    _position = 0;
    _syncedPosition = 0;
    _duration = _durationFor(target);
    _progressKnown = false;
    _completed = false;
    _played = status.state == 'playing';
    _remotePaused = status.state == 'paused';
    _reloadOnResume = false;
    _volumeWrites = 0;
    _muteWrites = 0;
    _pauseWrites = 0;
    _directStoppedPolls = 0;
    _state = status.state;
    _activeMode = mode == 'direct' || mode == 'relay' ? mode! : status.mode;
    _directStartedAt = _activeMode == 'direct' ? _now() : null;
    _ticks = 0;
    _failures = 0;
    _clearNext();
    _clearSeekGuard();
    _clearTail();
    final intro = store.playbackPreferences.autoSkip
        ? _skipRule(target).introSeconds
        : 0;
    _pendingIntroSeek = intro > 0 ? intro.toDouble() : null;
    _emit();
    await saving;
  }

  Future<void> _finishEpisode({required bool stopTransport}) async {
    final version = _playVersion;
    if (_duration > 0) {
      _position = _duration;
      _syncedPosition = _duration;
      _syncedIndex = _index;
      _progressKnown = true;
    }
    final saving = _saveHistory(completed: true, quiet: false);
    _started = false;
    _played = false;
    _clearTail();
    if (_sleepAtEpisodeEnd) {
      _sleepAtEpisodeEnd = false;
      await stop();
    } else {
      final target = _targetIndex;
      if (target != null) {
        await playEpisode(target, force: true);
      } else {
        _completed = true;
        _state = 'stopped';
        _clearNext();
        _emit();
        if (stopTransport && _current(version)) await _control('stop');
      }
    }
    await saving;
  }

  Future<void> _recover(String message) async {
    if (!_usable) return;
    if (_userPaused || _remotePaused || _recoveredEpisodes.contains(_index)) {
      _error = message;
      _emit();
      return;
    }
    final last = _lastRecoveryAt;
    if (last != null && _now().difference(last) < const Duration(seconds: 15)) {
      _emit();
      return;
    }
    _lastRecoveryAt = _now();
    _recoveredEpisodes.add(_index);
    await _playEpisode(
      _index,
      position: _syncedPosition,
      force: true,
      recovering: true,
    );
  }

  Future<void> _control(String command, {double position = 0}) async {
    if (!_usable) return;
    final version = _playVersion;
    final repository = this.repository;
    try {
      await _enqueue(() async {
        if (_current(version)) {
          await repository.castControl(command, position: position);
        }
      });
    } catch (error) {
      if (_current(version)) {
        _error = '$error';
        _emit();
      }
    }
  }

  void queueVolume(int value, {bool flush = false}) {
    if (!_usable || !_started || _busy || !_canVolume) return;
    final next = value.clamp(0, 100);
    _volume = next;
    _volumeKnown = true;
    _pendingVolume = next;
    _volumeTimer?.cancel();
    if (flush) {
      _pendingVolume = null;
      unawaited(_sendVolume(next));
    } else {
      _volumeTimer = Timer(const Duration(milliseconds: 250), () {
        final pending = _pendingVolume;
        _pendingVolume = null;
        if (pending != null) unawaited(_sendVolume(pending));
      });
    }
    _emit();
  }

  Future<void> _sendVolume(int value) async {
    if (!_usable) return;
    final version = _playVersion;
    final repository = this.repository;
    _volumeWrites++;
    try {
      await _enqueue(() async {
        if (_current(version)) await repository.castSetVolume(value);
      });
    } catch (error) {
      if (_current(version)) _error = '$error';
    } finally {
      if (_current(version)) {
        _volumeWrites--;
        _emit();
      }
    }
  }

  Future<void> setMute(bool muted) async {
    if (!_usable || !_started || _busy || !_canVolume) return;
    final version = _playVersion;
    final repository = this.repository;
    _muted = muted;
    _muteWrites++;
    _emit();
    try {
      await _enqueue(() async {
        if (_current(version)) await repository.castSetMute(muted);
      });
    } catch (error) {
      if (_current(version)) _error = '$error';
    } finally {
      if (_current(version)) {
        _muteWrites--;
        _emit();
      }
    }
  }

  Future<void> setQuality(int quality) async {
    if (!_usable ||
        quality < 0 ||
        quality == _quality ||
        quality != 0 &&
            _qualities.isNotEmpty &&
            !_qualities.contains(quality)) {
      return;
    }
    _quality = quality;
    if (_paused) {
      _clearNext();
      _reloadOnResume = true;
      _emit();
      return;
    }
    await playEpisode(_index, position: _syncedPosition, force: true);
  }

  Future<void> setRoute(int routeIndex) async {
    if (!_usable ||
        routeIndex < 0 ||
        routeIndex >= _routeCount ||
        routeIndex == _routeIndex) {
      return;
    }
    _routeIndex = routeIndex;
    if (_paused) {
      _clearNext();
      _reloadOnResume = true;
      _emit();
      return;
    }
    await playEpisode(_index, position: _syncedPosition, force: true);
  }

  Future<void> setRelayMode(String mode) async {
    if (!_usable || !_validMode(mode) || _relayMode == mode) return;
    final session = _startVersion;
    final previous = _relayMode;
    _relayMode = mode;
    _clearNext();
    try {
      await store.setCastRelayMode(mode);
      if (_usable && session == _startVersion && _relayMode == mode) {
        if (_paused) {
          _reloadOnResume = true;
          _emit();
        } else {
          await playEpisode(_index, position: _syncedPosition, force: true);
        }
      }
    } catch (error) {
      if (_usable && session == _startVersion) {
        _relayMode = previous;
        _error = '$error';
        _emit();
      }
    }
  }

  Future<void> switchDevice(CastDevice device) async {
    if (!_usable || device == _device) return;
    _device = device;
    unawaited(store.rememberCastDevice(device).catchError((Object _) {}));
    await _playEpisode(
      _index,
      position: _syncedPosition,
      force: true,
      stopPreviousDevice: true,
    );
  }

  void setMinimized(bool minimized) {
    if (!_usable || _minimized == minimized) return;
    _minimized = minimized;
    _notify();
  }

  void setSleepAtEpisodeEnd(bool enabled) {
    if (!_usable || _sleepAtEpisodeEnd == enabled) return;
    _sleepAtEpisodeEnd = enabled;
    if (enabled && _nextIndex != null) {
      if (_paused) {
        _clearNext();
        _reloadOnResume = true;
        _emit();
      } else {
        unawaited(playEpisode(_index, position: _syncedPosition, force: true));
      }
    } else {
      _emit();
    }
  }

  void _mediaCommand(MediaCommand command, Duration? position, {int? volume}) {
    if (!_usable || _busy) return;
    switch (command) {
      case MediaCommand.play:
        unawaited(setPlaying(true));
      case MediaCommand.pause:
        unawaited(setPlaying(false));
      case MediaCommand.toggle:
        unawaited(togglePlaying());
      case MediaCommand.next:
        if (hasNext) unawaited(playEpisode(_index + 1));
      case MediaCommand.previous:
        if (hasPrevious) unawaited(playEpisode(_index - 1));
      case MediaCommand.seek:
        if (position != null) unawaited(seekTo(position.inMilliseconds / 1000));
      case MediaCommand.volume:
        if (volume != null) queueVolume(volume, flush: false);
    }
  }

  void _syncMedia() {
    if (!_usable) return;
    MediaControls.instance.update(
      this,
      MediaState(
        title: detail.drama.title,
        subtitle: '${currentEpisode.title} · ${device.name}',
        artwork: repository.knownCover(detail.drama) ?? '',
        active: _busy || _started,
        playing: !_busy && _state == 'playing',
        position: Duration(milliseconds: (_position * 1000).round()),
        duration: Duration(milliseconds: (_duration * 1000).round()),
        rate: 1,
        hasPrevious: hasPrevious,
        hasNext: hasNext,
        remote: true,
        keepAliveAudio:
            _android && _activeMode == 'relay' && store.castKeepAliveAudio,
        canVolume: _canVolume,
        volume: _volumeKnown ? _volume : null,
        buffering: _busy || _state == 'loading',
        timeline: (_startVersion, _playVersion, _index),
      ),
      _mediaCommand,
    );
  }

  Future<void> _saveHistory({bool completed = false, bool quiet = true}) async {
    if (_detail == null ||
        _store == null ||
        _repository == null ||
        _incognito ||
        store.locked ||
        store.profileEpoch != _profileEpoch ||
        !_progressKnown ||
        _syncedIndex != _index) {
      return;
    }
    final position = completed && _duration > 0 ? _duration : _syncedPosition;
    if (position < .1) return;
    final target = store;
    final entry = WatchEntry(
      drama: repository.catalogUpdates.current(detail.drama),
      episode: currentEpisode.number,
      position: position,
      duration: _duration,
      updatedAt: _now(),
    );
    try {
      await target.saveWatch(entry, quiet: quiet);
    } catch (_) {}
  }

  Future<({int index, double position})> stop() {
    _startVersion++;
    return _stopSession();
  }

  Future<({int index, double position})> _stopSession() {
    final stopping = _stopping;
    if (stopping != null) return stopping;
    final result = (index: _syncedIndex, position: _syncedPosition);
    if (_detail == null) return Future.value(result);
    final saving = _saveHistory(quiet: false);
    final repository = this.repository;
    final onEnded = _onSessionEnded;
    _onSessionEnded = null;
    _leaving = true;
    _busy = false;
    _started = false;
    _playVersion++;
    _seekEpoch++;
    _pollToken = null;
    _timer?.cancel();
    _timer = null;
    _volumeTimer?.cancel();
    _volumeTimer = null;
    _pendingVolume = null;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    store.sessionListenable.removeListener(_environmentChanged);
    store.preferencesListenable.removeListener(_preferencesChanged);
    MediaControls.instance.release(this);
    final stoppingWork = repository
        .castControl('stop')
        .catchError((Object _) {});
    final pendingWork = _pending.catchError((Object _) {});
    _stopping = _completeStop(
      result,
      saving,
      stoppingWork,
      pendingWork,
      onEnded,
    );
    _notify();
    return _stopping!;
  }

  Future<({int index, double position})> _completeStop(
    ({int index, double position}) result,
    Future<void> saving,
    Future<void> stopping,
    Future<void> pending,
    void Function(int index, double position)? onEnded,
  ) async {
    await Future.wait([saving, stopping, pending]);
    _repository = null;
    _store = null;
    _detail = null;
    _device = null;
    _profileEpoch = null;
    _incognito = false;
    _index = 0;
    _syncedIndex = 0;
    _position = 0;
    _syncedPosition = 0;
    _duration = 0;
    _quality = 0;
    _qualities = const [];
    _routeIndex = 0;
    _routeCount = 1;
    _relayMode = 'auto';
    _activeMode = 'relay';
    _vpnWarning = false;
    _state = 'stopped';
    _error = null;
    _busy = false;
    _started = false;
    _leaving = false;
    _played = false;
    _completed = false;
    _progressKnown = false;
    _userPaused = false;
    _remotePaused = false;
    _reloadOnResume = false;
    _trackGeneration = 0;
    _volumeWrites = 0;
    _muteWrites = 0;
    _pauseWrites = 0;
    _ticks = 0;
    _failures = 0;
    _directStoppedPolls = 0;
    _canVolume = false;
    _volume = 0;
    _volumeKnown = false;
    _muted = false;
    _minimized = false;
    _sleepAtEpisodeEnd = false;
    _batteryOptimizationIgnored = true;
    _directStartedAt = null;
    _pendingIntroSeek = null;
    _lastRecoveryAt = null;
    _recoveredEpisodes.clear();
    _directFallbackEpisodes.clear();
    _unsupportedNextDevices.clear();
    _knownDurations.clear();
    _clearNext();
    _clearSeekGuard();
    _clearTail();
    _stopping = null;
    _notify();
    if (!_disposed && onEnded != null) {
      try {
        onEnded(result.index, result.position);
      } catch (_) {}
    }
    return result;
  }

  void _emit() {
    _syncMedia();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _startVersion++;
    _disposed = true;
    unawaited(_stopSession());
    super.dispose();
  }
}
