import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'resource_settings.dart';
import 'webdav_client.dart';
import 'webdav_sync_data.dart';
import 'telegram_store.dart';
import 'local_profiles.dart';

part 'webdav_sync_v2_controller.dart';

const _configKey = 'webdav.config';
const _lastSyncKey = 'webdav.lastSyncAt';

class WebDavSyncResult {
  const WebDavSyncResult({
    this.downloaded = false,
    this.uploaded = false,
    this.skipped = false,
  });

  final bool downloaded;
  final bool uploaded;
  final bool skipped;

  String get message {
    if (downloaded && uploaded) return tr('同步完成，已双向合并云端与本机记录');
    if (downloaded) return tr('同步完成，已拉取云端更新');
    if (uploaded) return tr('同步完成，已上传本机更新');
    return tr('同步完成，本机与云端已是最新');
  }
}

class WebDavSyncController extends ChangeNotifier {
  WebDavSyncController(
    this.store, {
    this.repository,
    this.clientFactory,
    DateTime Function()? clock,
    this.startDelay = const Duration(seconds: 2),
    this.debounceDelay = const Duration(seconds: 8),
    this.resumeCooldown = const Duration(seconds: 60),
    String? nodeId,
  }) : _providedNodeId = nodeId,
       _clock = clock ?? DateTime.now,
       _knownEpoch = store.profileEpoch {
    _loadConfig();
    store.sessionListenable.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    unawaited(_startAfterUnlock());
  }

  final LocalStore store;
  final AppRepository? repository;
  final WebDavClient Function(WebDavConfig config)? clientFactory;
  AppRepository? get _repository => repository;
  WebDavClient Function(WebDavConfig config)? get _clientFactory =>
      clientFactory;
  final DateTime Function() _clock;
  final Duration startDelay;
  final Duration debounceDelay;
  final Duration resumeCooldown;

  WebDavConfig _config = const WebDavConfig();
  DateTime? _lastSyncAt;
  String? _lastError;
  bool _syncing = false;
  bool _dirty = false;
  bool _disposed = false;
  int _knownEpoch;
  int _localMutationSeq = 0;
  String? _etag;
  String? _etagProfile;
  Timer? _timer;
  Future<void>? _active;
  bool _credentialLoaded = false;
  Future<void>? _credentialLoad;
  int? _credentialEpoch;
  ResourceSettings? _networkSettings;
  final String? _providedNodeId;
  String? _nodeId;
  String? _loadedSyncScope;
  SyncBaseline _baseline = {};
  HybridClock? _hybridClock;
  List<String> _retiredChunks = const [];
  final _remoteShardCache = <String, SyncShard>{};

  WebDavConfig get config => _config;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  bool get syncing => _syncing;
  bool get configured => _config.configured;
  bool get _canAutoSync =>
      !_disposed &&
      !store.locked &&
      _credentialLoaded &&
      _config.configured &&
      _config.autoSync;

  void _loadConfig() {
    final raw = store.preferences.getString(_configKey);
    var loaded = const WebDavConfig();
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          loaded = WebDavConfig.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {
        loaded = const WebDavConfig();
      }
    }
    _config = loaded;
    final lastMs = store.preferences.getInt(_lastSyncKey);
    if (lastMs != null && lastMs > 0) {
      _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(lastMs);
    }
    _credentialLoaded = _repository == null;
  }

  Future<void> ensureCredentialLoaded() async {
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    if (_disposed) throw StateError(tr('同步服务已关闭'));
    final epoch = store.profileEpoch;
    while (_credentialLoad != null && _credentialEpoch != epoch) {
      await _credentialLoad!.catchError((Object _) {});
    }
    if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
    if (_credentialLoaded) return;
    _credentialEpoch = epoch;
    await (_credentialLoad ??= _readCredential().whenComplete(() {
      _credentialLoad = null;
    }));
    if (!_currentEpoch(epoch) || !_credentialLoaded) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
  }

  Future<void> _readCredential() async {
    final repository = _repository!;
    final epoch = store.profileEpoch;
    if (_config.password.isNotEmpty) {
      await repository.saveWebDavCredential(_config.password);
      if (!_currentEpoch(epoch)) return;
      await _saveStoredConfig(_config);
      if (!_currentEpoch(epoch)) return;
    }
    final credential = await repository.loadWebDavCredential();
    if (!_currentEpoch(epoch)) return;
    _config = _config.copyWith(password: credential);
    _credentialLoaded = true;
    _lastError = null;
    _notify();
  }

  Future<void> _waitForCredentialLoad() async {
    while (_credentialLoad != null) {
      await _credentialLoad!.catchError((Object _) {});
    }
  }

  Future<void> _startAfterUnlock() async {
    if (store.locked || (!_config.configured && _config.password.isEmpty)) {
      return;
    }
    final epoch = store.profileEpoch;
    try {
      if (!_credentialLoaded) await ensureCredentialLoaded();
      if (_currentEpoch(epoch) && _canAutoSync) _schedule(startDelay);
    } catch (error) {
      if (!_currentEpoch(epoch)) return;
      _lastError = '$error';
      _notify();
    }
  }

  Future<void> _refreshNetworkSettings() async {
    final repository = _repository;
    if (repository == null) return;
    try {
      _networkSettings = await repository.syncNetworkSettings();
    } catch (_) {}
  }

  WebDavClient _client(WebDavConfig config) =>
      _clientFactory?.call(config) ??
      WebDavClient(
        config,
        proxyMode: _networkSettings?.proxyMode ?? 'auto',
        proxyUrl: _networkSettings?.proxyUrl ?? '',
        coreRequest: _repository?.supportsWebDavTransport == true
            ? _repository!.webDavRequest
            : null,
      );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onStoreChanged() {
    if (_disposed) return;
    if (store.profileEpoch == _knownEpoch) return;
    _knownEpoch = store.profileEpoch;
    _etag = null;
    _etagProfile = null;
    _loadedSyncScope = null;
    _baseline = {};
    _hybridClock = null;
    _retiredChunks = const [];
    _remoteShardCache.clear();
    _dirty = false;
    _timer?.cancel();
    _timer = null;
    if (_repository != null) {
      _credentialLoaded = false;
      _credentialEpoch = null;
      _config = _config.copyWith(password: '');
    }
    _lastError = null;
    unawaited(_startAfterUnlock());
    _notify();
  }

  void _onSyncDataChanged(bool immediate) {
    if (_disposed) return;
    _localMutationSeq++;
    _dirty = true;
    if (immediate && _canAutoSync) {
      _schedule(debounceDelay);
    }
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      if (_canAutoSync) unawaited(_autoSync());
    });
  }

  void onResumed() {
    if (!_canAutoSync) return;
    final last = _lastSyncAt;
    if (_dirty || last == null || _clock().difference(last) >= resumeCooldown) {
      unawaited(_autoSync());
    }
  }

  void onPaused() {
    if (!_canAutoSync || !_dirty) return;
    _timer?.cancel();
    _timer = null;
    unawaited(_autoSync());
  }

  Future<void> testConnection(WebDavConfig candidate) async {
    final current = identical(candidate, _config);
    if (current || (candidate.password.isEmpty && _config.configured)) {
      await ensureCredentialLoaded();
      if (current) candidate = _config;
    }
    candidate.validate();
    await _refreshNetworkSettings();
    await _client(candidate).testConnection();
  }

  Future<void> _saveStoredConfig(WebDavConfig config) =>
      store.preferences.setString(
        _configKey,
        jsonEncode(
          (_repository == null ? config : config.copyWith(password: ''))
              .toJson(),
        ),
      );

  Future<void> saveConfig(WebDavConfig next) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    final epoch = store.profileEpoch;
    final pendingPassword =
        !_credentialLoaded &&
        next.password.isEmpty &&
        next.url == _config.url &&
        next.username == _config.username;
    if (next.password.isEmpty) {
      await ensureCredentialLoaded();
      if (pendingPassword) next = next.copyWith(password: _config.password);
    } else {
      await _waitForCredentialLoad();
      if (!_currentEpoch(epoch)) {
        throw StateError(tr('当前用户已变更，请重试'));
      }
    }
    next.validate();
    final cleaned = next.copyWith(
      url: next.url.trim(),
      directory: next.directory.trim(),
    );
    final repository = _repository;
    if (repository != null) {
      await repository.saveWebDavCredential(cleaned.password);
    }
    await _saveStoredConfig(cleaned);
    if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
    _config = cleaned;
    _credentialLoaded = true;
    _credentialEpoch = epoch;
    _etag = null;
    _etagProfile = null;
    _lastError = null;
    _timer?.cancel();
    _timer = null;
    _notify();
  }

  Future<void> setAutoSync(bool enabled) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    await ensureCredentialLoaded();
    final next = _config.copyWith(autoSync: enabled);
    await _saveStoredConfig(next);
    _config = next;
    _timer?.cancel();
    _timer = null;
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  Future<void> clearConfig() async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    final epoch = store.profileEpoch;
    await _waitForCredentialLoad();
    if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
    _timer?.cancel();
    _timer = null;
    await _repository?.saveWebDavCredential('');
    await store.preferences.remove(_configKey);
    await store.preferences.remove(_lastSyncKey);
    _config = const WebDavConfig();
    _lastSyncAt = null;
    _lastError = null;
    _etag = null;
    _etagProfile = null;
    _dirty = false;
    _credentialLoaded = true;
    _credentialEpoch = epoch;
    _notify();
  }

  Future<WebDavSyncResult> syncNow() =>
      _runExclusive(() => _sync(manual: true));

  Future<void> pushOverwrite() => _runExclusive(() async {
    await ensureCredentialLoaded();
    await _refreshNetworkSettings();
    _requireReady();
    await _syncV2(manual: true, mode: 'push');
  });

  Future<void> pullOverwrite() => _runExclusive(() async {
    await ensureCredentialLoaded();
    await _refreshNetworkSettings();
    _requireReady();
    await _syncV2(manual: true, mode: 'pull');
  });

  Future<void> _autoSync() async {
    if (_syncing || !_canAutoSync) return;
    try {
      await _runExclusive(() => _sync(manual: false));
    } catch (_) {}
  }

  void _requireReady() {
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    if (!_config.configured) throw StateError(tr('请先配置 WebDAV 服务器'));
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) async {
    while (_active != null) {
      await _active;
      if (_disposed) throw StateError(tr('同步服务已关闭'));
    }
    final completer = Completer<void>();
    _active = completer.future;
    _syncing = true;
    _notify();
    try {
      final result = await action();
      _lastError = null;
      return result;
    } catch (failure) {
      _lastError = '$failure';
      DiaryService.add('[WebDAV] 同步失败：$failure');
      rethrow;
    } finally {
      _syncing = false;
      _active = null;
      completer.complete();
      _notify();
      if (_dirty && _canAutoSync && _timer == null && _lastError == null) {
        _schedule(debounceDelay);
      }
    }
  }

  Future<WebDavSyncResult> _sync({required bool manual}) async {
    await ensureCredentialLoaded();
    await _refreshNetworkSettings();
    _requireReady();
    return _syncV2(manual: manual);
  }

  Future<void> _recordSuccess() async {
    final now = _clock();
    _lastSyncAt = now;
    _lastError = null;
    await store.preferences.setInt(_lastSyncKey, now.millisecondsSinceEpoch);
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    store.sessionListenable.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    super.dispose();
  }
}
