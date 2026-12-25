import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'app_device.dart';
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
  final Set<String> _wifiPausedIds = {};
  bool _wifiBlocked = false;
  bool _wifiChecking = false;
  bool _disposed = false;
  List<DownloadJob> _jobs = const [];
  bool get networkBlocked => _wifiBlocked;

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
      (_hasActiveWork ||
          (_foreground && _watchers > 0) ||
          _wifiPausedIds.isNotEmpty);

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
        unawaited(_checkWifiPolicy());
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
    if (policyKey != _policyKey) {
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
      unawaited(_checkWifiPolicy());
    }
    final sourcesKey = [for (final site in store.sources) site.id].join(',');
    if (_epoch != store.profileEpoch) {
      _epoch = store.profileEpoch;
      _sourcesKey = sourcesKey;
      _request++;
      _inFlight = null;
      _refreshQueued = false;
      _replace(const []);
      _updateTimer();
      unawaited(refresh());
      return;
    }
    if (_sourcesKey != sourcesKey) {
      _sourcesKey = sourcesKey;
      unawaited(refresh());
    }
  }

  Future<void> _checkWifiPolicy() async {
    if (_disposed || _wifiChecking || !available) return;
    _wifiChecking = true;
    try {
      final wifiOnly = store.downloadPreferences.wifiOnly;
      final cellular = wifiOnly && await AppDevice.networkType() == 'cellular';
      if (_disposed) return;
      if (_wifiBlocked != cellular) {
        _wifiBlocked = cellular;
        notifyListeners();
      }
      if (cellular) {
        final ids = [
          for (final job in _jobs)
            if (job.active) job.id,
        ];
        _wifiPausedIds.addAll(ids);
        if (ids.isNotEmpty) {
          await repository.controlDownloadBatch('pause', ids);
          await refresh();
        }
      } else if (_wifiPausedIds.isNotEmpty) {
        final ids = _wifiPausedIds.toList();
        _wifiPausedIds.clear();
        final result = await repository.controlDownloadBatch('resume', ids);
        _wifiPausedIds.addAll(result.failures.keys);
        await refresh();
      }
    } catch (_) {
    } finally {
      _wifiChecking = false;
      _updateTimer();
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
    _wifiPausedIds.clear();
    _wifiBlocked = false;
    _replace(const []);
  }

  static String _signature(List<DownloadJob> jobs) => [
    for (final job in jobs)
      '${job.id}|${job.state}|${job.progress}|${job.bytes}|${job.total}|'
          '${job.actualQuality}|${job.error}|${job.drama.title}|'
          '${job.revision}|${job.danmakuCached}|${job.danmakuCount}',
  ].join('\n');

  void _replace(List<DownloadJob> jobs) {
    if (identical(jobs, _jobs) || _signature(jobs) == _signature(_jobs)) {
      return;
    }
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
    try {
      do {
        _refreshQueued = false;
        final request = _request;
        try {
          final jobs = await repository.downloads();
          if (!_disposed && request == _request) _replace(jobs);
        } catch (_) {}
        if (!_disposed && request == _request) _updateTimer();
      } while (!_disposed &&
          available &&
          _refreshQueued &&
          identical(_inFlight, completer.future));
    } finally {
      if (identical(_inFlight, completer.future)) _inFlight = null;
      if (!completer.isCompleted) completer.complete();
      if (!_disposed && available) unawaited(_checkWifiPolicy());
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
