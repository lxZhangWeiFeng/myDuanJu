import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'download_wifi_policy.dart';
import 'background_downloads.dart';
import 'local_store.dart';
import 'models.dart';

class DownloadOverview extends ChangeNotifier {
  DownloadOverview(this.repository, this.store, {this.interval = _interval}) {
    _storeChanges.addListener(_sync);
    repository.addDownloadListener(_onDownloadsChanged);
    _sync();
  }

  static const _interval = Duration(seconds: 2);
  final AppRepository repository;
  final LocalStore store;
  final Duration interval;
  late final _storeChanges = Listenable.merge([
    store.sessionListenable,
    store.sourceListenable,
    store.preferencesListenable,
  ]);
  Timer? _timer;
  int? _epoch;
  String? _sourcesKey;
  String? _policyKey;
  int _request = 0;
  Future<void>? _inFlight;
  bool _refreshQueued = false;
  bool _foreground = true;
  int _watchers = 0;
  DownloadWifiPolicy _wifi = DownloadWifiPolicy();
  bool _wifiChecking = false;
  bool _disposed = false;
  List<DownloadJob> _jobs = const [];
  Map<String, int> _missing = const {};
  String? _error;
  String? get error => _error;

  void _setError(String? value) {
    if (_error == value) return;
    _error = value;
    if (!_disposed) notifyListeners();
  }

  bool get networkBlocked => _wifi.blocked;

  bool get available => store.canDownload && repository.supportsDownloads;
  bool get polling => _timer?.isActive ?? false;
  List<DownloadJob> get jobs => _jobs;
  int get active => _jobs.where((job) => job.active || job.converting).length;
  int get completed => _jobs.where((job) => job.completed).length;
  int get completedBytes => _jobs
      .where((job) => job.completed)
      .fold(0, (total, job) => total + job.bytes);
  DownloadJob? get current =>
      _jobs.where((job) => job.state == 'downloading').firstOrNull ??
      _jobs.where((job) => job.active).firstOrNull;

  bool get _hasActiveWork =>
      active > 0 || _jobs.any((job) => job.state == 'removing');

  bool get _shouldPoll =>
      !_disposed &&
      available &&
      (_hasActiveWork || (_foreground && _watchers > 0) || _wifi.hasPausedJobs);

  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    _updateTimer();
    if (foreground && available) {
      unawaited(refresh());
    }
  }

  void watch() {
    if (_disposed) return;
    _watchers++;
    _updateTimer();
    if (_foreground && available) {
      unawaited(refresh());
    }
  }

  void unwatch() {
    if (_watchers > 0) _watchers--;
    _updateTimer();
  }

  void _onDownloadsChanged() {
    if (!_disposed && available) unawaited(refresh());
  }

  void _updateTimer() {
    if (_shouldPoll) {
      _timer ??= Timer.periodic(interval, (_) {
        if (_inFlight == null) unawaited(refresh());
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _sync() {
    if (!available) {
      _stop();
      return;
    }
    final preferences = store.downloadPreferences;
    final policyKey =
        '${store.profileEpoch}:${preferences.wifiOnly}:${preferences.hlsConcurrency}:${preferences.speedLimitKBps}';
    final policyChanged = policyKey != _policyKey;
    if (policyChanged) {
      _policyKey = policyKey;
      unawaited(BackgroundDownloads.setWifiOnly(preferences.wifiOnly));
      unawaited(
        repository
            .downloadPolicy(
              hlsConcurrency: preferences.hlsConcurrency,
              speedLimitKBps: preferences.speedLimitKBps,
            )
            .catchError((Object _) {}),
      );
    }
    final sourcesKey = [for (final site in store.sources) site.id].join(',');
    if (_epoch != store.profileEpoch) {
      _epoch = store.profileEpoch;
      _wifi = DownloadWifiPolicy();
      _sourcesKey = sourcesKey;
      _request++;
      _inFlight = null;
      _refreshQueued = false;
      _setError(null);
      _replace(const []);
      _updateTimer();
      unawaited(refresh());
      return;
    }
    if (_sourcesKey != sourcesKey || policyChanged) {
      _sourcesKey = sourcesKey;
      unawaited(refresh());
    }
  }

  Future<void> _checkWifiPolicy() async {
    if (_disposed || _wifiChecking || !available) return;
    _wifiChecking = true;
    final policy = _wifi;
    final key = _policyKey;
    final jobs = _jobs;
    final wasBlocked = networkBlocked;
    try {
      final changed = await policy.update(
        wifiOnly: store.downloadPreferences.wifiOnly,
        jobs: jobs,
        control: repository.controlDownloadBatch,
        current: () =>
            !_disposed &&
            policy == _wifi &&
            key == _policyKey &&
            identical(jobs, _jobs),
      );
      if (changed && !_disposed && policy == _wifi) await refresh();
    } catch (_) {
    } finally {
      _wifiChecking = false;
      if (!_disposed && wasBlocked != networkBlocked) notifyListeners();
      _updateTimer();
      if (key != _policyKey || !identical(jobs, _jobs)) {
        unawaited(_checkWifiPolicy());
      }
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _epoch = null;
    _sourcesKey = null;
    _request++;
    _inFlight = null;
    _refreshQueued = false;
    _wifi = DownloadWifiPolicy();
    _setError(null);
    _replace(const []);
  }

  static String _signature(List<DownloadJob> jobs) => [
    for (final job in jobs)
      '${job.id}|${job.state}|${job.progress}|${job.bytes}|${job.total}|'
          '${job.actualQuality}|${job.error}|${job.drama.title}|'
          '${job.revision}|${job.danmakuCached}|${job.danmakuCount}',
  ].join('\n');

  void _replace(List<DownloadJob> jobs) {
    final missing = available
        ? repository.missingSourceDownloads()
        : const <String, int>{};
    if (mapEquals(_missing, missing) &&
        (identical(jobs, _jobs) || _signature(jobs) == _signature(_jobs))) {
      return;
    }
    _missing = missing;
    _jobs = jobs;
    if (!_disposed) notifyListeners();
  }

  Future<void> refresh() async {
    if (_disposed || !available) return;
    if (_inFlight != null) {
      _refreshQueued = true;
      await _inFlight;
      final followUp = _inFlight;
      if (followUp != null) await followUp;
      return;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    var fresh = false;
    try {
      do {
        _refreshQueued = false;
        final request = _request;
        try {
          final jobs = await repository.downloads();
          fresh = !_disposed && request == _request;
          if (fresh) {
            _setError(null);
            _replace(jobs);
          }
        } catch (failure) {
          fresh = false;
          if (!_disposed && request == _request) _setError('$failure');
        }
        if (!_disposed && request == _request) _updateTimer();
      } while (!_disposed &&
          available &&
          _refreshQueued &&
          identical(_inFlight, completer.future));
    } finally {
      if (identical(_inFlight, completer.future)) _inFlight = null;
      if (!completer.isCompleted) completer.complete();
      if (fresh && !_disposed && available) unawaited(_checkWifiPolicy());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _storeChanges.removeListener(_sync);
    repository.removeDownloadListener(_onDownloadsChanged);
    super.dispose();
  }
}
