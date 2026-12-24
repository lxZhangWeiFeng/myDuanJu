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
    AppRepository? repository,
    WebDavClient Function(WebDavConfig config)? clientFactory,
    DateTime Function()? clock,
    this.startDelay = const Duration(seconds: 2),
    this.debounceDelay = const Duration(seconds: 8),
    this.resumeCooldown = const Duration(seconds: 60),
  }) : _repository = repository,
       _clientFactory = clientFactory,
       _clock = clock ?? DateTime.now,
       _knownEpoch = store.profileEpoch {
    _configReady = _loadConfig();
    store.sessionListenable.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    if (_canAutoSync) _schedule(startDelay);
  }

  final LocalStore store;
  final AppRepository? _repository;
  final WebDavClient Function(WebDavConfig config)? _clientFactory;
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
  late final Future<void> _configReady;
  ResourceSettings? _networkSettings;

  WebDavConfig get config => _config;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  bool get syncing => _syncing;
  bool get configured => _config.configured;
  bool get _canAutoSync =>
      !_disposed && !store.locked && _config.configured && _config.autoSync;

  Future<void> _loadConfig() async {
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
    if (_repository != null) {
      try {
        if (loaded.password.isNotEmpty) {
          await _repository.saveWebDavCredential(loaded.password);
          loaded = loaded.copyWith(password: '');
          await store.preferences.setString(
            _configKey,
            jsonEncode(loaded.toJson()),
          );
        }
        final credential = await _repository.loadWebDavCredential();
        if (loaded.password.isEmpty && credential.isNotEmpty) {
          loaded = loaded.copyWith(password: credential);
        }
      } catch (_) {}
    }
    _config = loaded;
    final lastMs = store.preferences.getInt(_lastSyncKey);
    if (lastMs != null && lastMs > 0) {
      _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(lastMs);
    }
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  Future<void> _refreshNetworkSettings() async {
    final repository = _repository;
    if (repository == null) return;
    try {
      _networkSettings = await repository.resourceSettings();
    } catch (_) {}
  }

  WebDavClient _client(WebDavConfig config) =>
      _clientFactory?.call(config) ??
      WebDavClient(
        config,
        proxyMode: _networkSettings?.proxyMode ?? 'auto',
        proxyUrl: _networkSettings?.proxyUrl ?? '',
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
    _dirty = false;
    _timer?.cancel();
    _timer = null;
    if (_canAutoSync) _schedule(startDelay);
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
    await _configReady;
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
    await _configReady;
    next.validate();
    final cleaned = next.copyWith(
      url: next.url.trim(),
      directory: next.directory.trim(),
    );
    if (_repository != null) {
      await _repository.saveWebDavCredential(cleaned.password);
    }
    await _saveStoredConfig(cleaned);
    _config = cleaned;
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
    await _configReady;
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
    await _configReady;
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
    _notify();
  }

  Future<WebDavSyncResult> syncNow() =>
      _runExclusive(() => _sync(manual: true));

  Future<void> pushOverwrite() => _runExclusive(() async {
    await _configReady;
    await _refreshNetworkSettings();
    _requireReady();
    final config = _config;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final startSeq = _localMutationSeq;
    final snapshot = await store.exportSyncSnapshot();
    final client = _client(config);
    final remote = await client.download(fileName);
    final etag = await client.upload(
      fileName,
      snapshot.encode(),
      ifMatch: remote.notFound ? null : remote.etag,
    );
    _etag = etag;
    _etagProfile = profileId;
    if (_localMutationSeq == startSeq) _dirty = false;
    await _recordSuccess();
    DiaryService.add('[WebDAV] 已用本机记录覆盖云端（$fileName）');
  });

  Future<void> pullOverwrite() => _runExclusive(() async {
    await _configReady;
    await _refreshNetworkSettings();
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final downloaded = await _client(config).download(fileName);
    if (downloaded.notFound || downloaded.content == null) {
      throw WebDavException(tr('云端暂无当前用户的同步记录'));
    }
    final remote = SyncSnapshot.decode(downloaded.content!);
    final applied = await store.applySyncSnapshot(remote, epoch: epoch);
    if (!applied) throw StateError(tr('当前用户已变更，请重试'));
    _etag = downloaded.etag;
    _etagProfile = profileId;
    _dirty = false;
    await _recordSuccess();
    DiaryService.add('[WebDAV] 已用云端记录覆盖本机（$fileName）');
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
    await _configReady;
    await _refreshNetworkSettings();
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final client = _client(config);
    final startSeq = _localMutationSeq;
    var downloadedAny = false;
    var uploadedAny = false;

    for (var attempt = 0; attempt <= 2; attempt++) {
      final canConditional =
          attempt == 0 &&
          !manual &&
          !_dirty &&
          _etag != null &&
          _etagProfile == profileId;
      final remoteResult = await client.download(
        fileName,
        ifNoneMatch: canConditional ? _etag : null,
      );
      if (remoteResult.notModified) {
        _etag = remoteResult.etag ?? _etag;
        _etagProfile = profileId;
        await _recordSuccess();
        return const WebDavSyncResult(skipped: true);
      }

      final local = await store.exportSyncSnapshot();
      if (store.locked || store.profileEpoch != epoch) {
        return const WebDavSyncResult(skipped: true);
      }
      final remote = remoteResult.notFound
          ? SyncSnapshot.empty()
          : SyncSnapshot.decode(remoteResult.content!);
      final merged = mergeSyncSnapshots(local, remote, now: _clock());
      if (merged.localChanged) {
        final applied = await store.applySyncSnapshot(
          merged.merged,
          epoch: epoch,
        );
        if (!applied) return const WebDavSyncResult(skipped: true);
        downloadedAny = true;
      }
      if (remoteResult.notFound || merged.remoteChanged) {
        try {
          _etag = await client.upload(
            fileName,
            merged.merged.encode(),
            ifMatch: remoteResult.notFound ? null : remoteResult.etag,
          );
          _etagProfile = profileId;
          uploadedAny = true;
        } on WebDavException catch (failure) {
          if (failure.statusCode == HttpStatus.preconditionFailed &&
              attempt < 2) {
            continue;
          }
          rethrow;
        }
      } else {
        _etag = remoteResult.etag;
        _etagProfile = profileId;
      }
      break;
    }

    if (_localMutationSeq == startSeq) _dirty = false;
    await _recordSuccess();
    if (downloadedAny || uploadedAny) {
      DiaryService.add(
        '[WebDAV] 同步完成（$fileName，拉取：$downloadedAny，上传：$uploadedAny）',
      );
    }
    return WebDavSyncResult(downloaded: downloadedAny, uploaded: uploadedAny);
  }

  Future<void> _recordSuccess() async {
    final now = _clock();
    _lastSyncAt = now;
    _lastError = null;
    await store.preferences.setInt(_lastSyncKey, now.millisecondsSinceEpoch);
  }

  static String _fileName(String profileId) => 'sync-$profileId.json';

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    store.sessionListenable.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    super.dispose();
  }
}
