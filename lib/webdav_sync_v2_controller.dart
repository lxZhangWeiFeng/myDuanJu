part of 'webdav_sync.dart';

final _syncChunkPathPattern = RegExp(
  r'^chunks/[a-f0-9]{64}/(history|follows|prefs|sources|channels)\.json\.gz$',
);
const _maxRetiredChunks = 128;

List<String> _decodeRetiredChunks(Object? raw) {
  if (raw is! List) return const [];
  final seen = <String>{};
  final paths = <String>[];
  for (final item in raw) {
    if (item is String &&
        _syncChunkPathPattern.hasMatch(item) &&
        seen.add(item)) {
      paths.add(item);
      if (paths.length >= _maxRetiredChunks) break;
    }
  }
  return paths;
}

class _RemoteSyncV2 {
  const _RemoteSyncV2({
    this.manifest,
    this.etag,
    this.shards = const {},
    this.notModified = false,
    this.legacy = false,
  });
  final SyncManifest? manifest;
  final String? etag;
  final Map<String, SyncShard> shards;
  final bool notModified;
  final bool legacy;
}

extension _WebDavSyncV2 on WebDavSyncController {
  bool _currentEpoch(int epoch) =>
      !_disposed && !store.locked && store.profileEpoch == epoch;

  Future<void> _loadSyncState(String scope, int epoch) async {
    if (_loadedSyncScope == scope && _hybridClock != null) return;
    var node =
        _providedNodeId ??
        _nodeId ??
        store.preferences.getString('webdav.nodeId');
    if (node == null || !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(node)) {
      node = randomProfileToken();
      await store.preferences.setString('webdav.nodeId', node);
    }
    _nodeId = node;
    final raw = await store.readSyncV2State(scope, epoch: epoch);
    if (!_currentEpoch(epoch)) return;
    _baseline = decodeSyncBaseline(raw['baseline']);
    _retiredChunks = _decodeRetiredChunks(raw['retiredChunks']);
    HybridClock? saved;
    try {
      saved = HybridClock.fromJson(raw['hlc']).bounded(_clock());
    } catch (_) {}
    _hybridClock = HybridClock(
      physicalMs: saved?.physicalMs ?? 0,
      logical: saved?.logical ?? 0,
      nodeId: node,
    );
    _loadedSyncScope = scope;
    _remoteShardCache.clear();
  }

  Future<Map<String, SyncShard>> _exportV2(
    String node,
    int epoch,
    Set<String> enabled,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final sequence = _localMutationSeq;
      final values = await Future.wait<Object>([
        store.exportSyncSnapshot(),
        if (enabled.contains('prefs'))
          _repository?.exportSyncPreferences(store) ??
              store.exportSyncPreferences()
        else
          Future.value(const <String, Object?>{}),
        if (enabled.contains('sources') && store.profile.admin)
          _repository?.exportSyncSources(store) ?? store.exportSyncSources()
        else
          Future.value(const <String, Object?>{}),
        if (enabled.contains('channels'))
          store.exportSyncChannels()
        else
          Future.value(const <String, Object?>{}),
      ]);
      if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
      if (sequence != _localMutationSeq && attempt < 2) continue;
      return createSyncShards(
        values[0] as SyncSnapshot,
        preferences: values[1] as Map<String, Object?>,
        sources: values[2] as Map<String, Object?>,
        channels: enabled.contains('channels')
            ? TelegramStore.fromJson(
                Map<String, dynamic>.from(values[3] as Map),
              )
            : const TelegramStore(),
        nodeId: node,
        now: _clock(),
      );
    }
  }

  Future<_RemoteSyncV2> _readRemoteV2(
    WebDavClient client,
    String root,
    Set<String> enabled,
    String profileId,
    int epoch, {
    String? ifNoneMatch,
  }) async {
    final downloaded = await client.download(
      '$root/manifest.json',
      ifNoneMatch: ifNoneMatch,
    );
    if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
    if (downloaded.notModified) {
      return _RemoteSyncV2(notModified: true, etag: downloaded.etag);
    }
    if (downloaded.notFound) {
      final candidates = <String>[
        '$root/sync-$profileId.json',
        '$root/profile-$profileId.json',
        'sync-$profileId.json',
        'profile-$profileId.json',
      ];
      for (final file in candidates.toSet()) {
        final legacy = await client.download(file);
        if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
        if (!legacy.notFound && legacy.content != null) {
          final shards = createSyncShards(
            SyncSnapshot.decode(legacy.content!),
            nodeId: _nodeId!,
            now: _clock(),
          );
          return _RemoteSyncV2(
            shards: {
              for (final name in enabled)
                if (name == 'history' || name == 'follows') name: shards[name]!,
            },
            legacy: true,
          );
        }
      }
      return const _RemoteSyncV2();
    }
    if (downloaded.content == null) throw WebDavException(tr('云端同步清单格式无效'));
    final manifest = SyncManifest.decode(downloaded.content!);
    final shards = <String, SyncShard>{};
    for (final name in enabled) {
      final descriptor = manifest.shards[name];
      if (descriptor == null) continue;
      final cacheKey = '$name:${descriptor.hash}';
      if (_remoteShardCache[cacheKey] case final cached?) {
        shards[name] = cached;
        continue;
      }
      final result = await client.downloadBytes('$root/${descriptor.path}');
      if (!_currentEpoch(epoch)) throw StateError(tr('当前用户已变更，请重试'));
      if (result.notFound || result.bytes == null) {
        throw WebDavException(tr('云端同步分片暂不可用，请重新同步'));
      }
      final shard = SyncShard.decodeGzip(
        name,
        result.bytes!,
        expectedHash: descriptor.hash,
        now: _clock(),
      );
      _remoteShardCache.removeWhere((key, _) => key.startsWith('$name:'));
      _remoteShardCache[cacheKey] = shard;
      shards[name] = shard;
    }
    return _RemoteSyncV2(
      manifest: manifest,
      etag: downloaded.etag,
      shards: shards,
    );
  }

  String _valueSignature(SyncShard? shard) => canonicalSyncJson({
    for (final entry
        in shard?.fields.entries ?? const <MapEntry<String, SyncField>>[])
      entry.key: {'value': entry.value.value, 'deleted': entry.value.deleted},
  });

  Future<bool> _applyV2(
    Map<String, SyncShard> merged,
    Map<String, SyncShard> local,
    Set<String> enabled,
    Set<String> restoring,
    int epoch,
  ) async {
    var changed = false;
    if (!_currentEpoch(epoch)) return false;
    if (enabled.any(
      (name) =>
          {'history', 'follows'}.contains(name) &&
          (restoring.contains(name) ||
              _valueSignature(local[name]) != _valueSignature(merged[name])),
    )) {
      final all = {
        ...local,
        for (final name in enabled)
          if (merged[name] != null) name: merged[name]!,
      };
      final applied = await store.applySyncSnapshot(
        syncSnapshotFromShards(all, now: _clock()),
        epoch: epoch,
      );
      if (!applied) return false;
      await store.markSyncShardsRestored(
        restoring.intersection({'history', 'follows'}),
        epoch: epoch,
      );
      changed = true;
    }
    if (!_currentEpoch(epoch)) return changed;
    if (enabled.contains('prefs') &&
        merged['prefs'] != null &&
        (restoring.contains('prefs') ||
            _valueSignature(local['prefs']) !=
                _valueSignature(merged['prefs']))) {
      final data = syncPreferencesFromShard(merged['prefs']!);
      final applied =
          await (_repository?.applySyncPreferences(store, data, epoch: epoch) ??
              store.applySyncPreferences(data, epoch: epoch));
      if (applied) {
        if (restoring.contains('prefs')) {
          await store.markSyncShardsRestored({'prefs'}, epoch: epoch);
        }
        changed = true;
      }
    }
    if (!_currentEpoch(epoch)) return changed;
    if (enabled.contains('sources') &&
        merged['sources'] != null &&
        (restoring.contains('sources') ||
            _valueSignature(local['sources']) !=
                _valueSignature(merged['sources']))) {
      final data = syncSourcesFromShard(merged['sources']!);
      final applied =
          await (_repository?.applySyncSources(store, data, epoch: epoch) ??
              store.applySyncSources(data, epoch: epoch));
      if (applied) {
        if (restoring.contains('sources')) {
          await store.markSyncShardsRestored({'sources'}, epoch: epoch);
        }
        changed = true;
      }
    }
    if (_currentEpoch(epoch) &&
        enabled.contains('channels') &&
        merged['channels'] != null &&
        (restoring.contains('channels') ||
            _valueSignature(local['channels']) !=
                _valueSignature(merged['channels']))) {
      final applied = await store.applySyncChannels(
        telegramStoreFromShard(
          merged['channels']!,
        ).toJson(includeVaultLock: false),
        epoch: epoch,
      );
      if (applied) {
        await store.markSyncShardsRestored({'channels'}, epoch: epoch);
        changed = true;
      }
    }
    return changed;
  }

  SyncShard _restoreShard(
    SyncShard cloud,
    SyncShard local,
    Map<String, SyncBaselineEntry> baseline,
  ) {
    if (cloud.name != 'history' && cloud.name != 'follows') return cloud;
    final additions = <String, SyncField>{};
    for (final entry in local.fields.entries) {
      final key = entry.key, field = entry.value;
      if (field.deleted ||
          cloud.fields.containsKey(key) ||
          baseline.containsKey(key) ||
          key == 'searches/@order') {
        continue;
      }
      if (key.startsWith('followStates/')) {
        final favorite = key.replaceFirst('followStates/', 'favorites/');
        if (cloud.fields.containsKey(favorite) ||
            baseline.containsKey(favorite) ||
            local.fields[favorite]?.deleted != false) {
          continue;
        }
      }
      final boundary = cloud.fields['${key.split('/').first}/*'];
      if (boundary != null && field.clock.compareTo(boundary.clock) <= 0) {
        continue;
      }
      additions[key] = field;
    }
    return additions.isEmpty
        ? cloud
        : SyncShard(cloud.name, {...cloud.fields, ...additions});
  }

  Future<WebDavSyncResult> _syncV2({
    required bool manual,
    String mode = 'merge',
  }) async {
    final epoch = store.profileEpoch;
    final profile = store.profile;
    final config = _config;
    final key = profileSyncKey(profile), root = 'v2/${profileSyncKey(profile)}';
    final scope = syncContentHash(
      '${config.targetDirectoryUri()}|$key',
    ).substring(0, 32);
    final enabled = config.enabledShards
      ..removeWhere((name) => name == 'sources' && !profile.admin);
    if (enabled.isEmpty) {
      await _recordSuccess();
      return const WebDavSyncResult(skipped: true);
    }
    await _loadSyncState(scope, epoch);
    if (!_currentEpoch(epoch)) return const WebDavSyncResult(skipped: true);
    final node = _nodeId!;
    final baseline = _baseline;
    final cursor = SyncClockCursor(_hybridClock!, _clock());
    final client = _client(config);
    final startSequence = _localMutationSeq;
    final incomplete = store.incompleteSyncShards.intersection(enabled);
    final pending = <String, SyncShard>{};
    final prepared = <String>{};
    var uploaded = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      final conditional =
          attempt == 0 &&
          !manual &&
          incomplete.isEmpty &&
          !_dirty &&
          _etagProfile == scope &&
          _etag != null;
      final remote = await _readRemoteV2(
        client,
        root,
        enabled,
        profile.id,
        epoch,
        ifNoneMatch: conditional ? _etag : null,
      );
      if (remote.notModified) {
        _etag = remote.etag ?? _etag;
        await _recordSuccess();
        return const WebDavSyncResult(skipped: true);
      }
      if (mode == 'pull' && remote.manifest == null && !remote.legacy) {
        throw WebDavException(tr('云端暂无当前用户的同步记录'));
      }
      if (remote.manifest != null) cursor.tick(remote.manifest!.clock);
      for (final shard in remote.shards.values) {
        cursor.tick(shard.modifiedClock);
      }
      final recovering = mode == 'merge'
          ? incomplete.intersection(remote.shards.keys.toSet())
          : const <String>{};
      final rawLocal = await _exportV2(node, epoch, enabled);
      final exportedSequence = _localMutationSeq;
      final local = <String, SyncShard>{...rawLocal};
      for (final name in enabled) {
        if (recovering.contains(name)) continue;
        final stampBase = <String, SyncBaselineEntry>{
          ...baseline[name] ?? const {},
          for (final entry
              in pending[name]?.fields.entries ??
                  const <MapEntry<String, SyncField>>[])
            entry.key: SyncBaselineEntry(
              entry.value.fingerprint,
              entry.value.clock,
            ),
        };
        local[name] = stampSyncShard(
          rawLocal[name]!,
          stampBase,
          cursor,
          inferDeletions: mode == 'push' || !incomplete.contains(name),
        );
        pending[name] = local[name]!;
      }
      final merged = <String, SyncShard>{...local};
      for (final name in enabled) {
        final cloud = remote.shards[name] ?? SyncShard(name, const {});
        if (mode == 'pull') {
          if (remote.shards.containsKey(name)) merged[name] = cloud;
        } else if (mode == 'push') {
          final source = local[name]!.fields;
          final fields = <String, SyncField>{
            for (final entry in cloud.fields.entries)
              if (!source.containsKey(entry.key))
                entry.key: SyncField(
                  null,
                  cursor.tick(entry.value.clock),
                  deleted: true,
                ),
          };
          final ordered = name == 'history'
              ? source.entries.toList().reversed
              : source.entries;
          for (final entry in [
            ...source.entries.where((entry) => entry.key.endsWith('/*')),
            ...ordered.where((entry) => !entry.key.endsWith('/*')),
          ]) {
            fields[entry.key] = entry.value.withClock(
              cursor.tick(cloud.fields[entry.key]?.clock),
            );
          }
          merged[name] = SyncShard(name, fields);
        } else if (recovering.contains(name)) {
          merged[name] = _restoreShard(
            cloud,
            rawLocal[name]!,
            baseline[name] ?? const {},
          );
        } else {
          merged[name] = mergeSyncShards(
            local[name]!,
            cloud,
            baseline: baseline[name] ?? const {},
          );
        }
      }
      var etag = remote.etag;
      var nextRetired = List<String>.of(_retiredChunks);
      if (mode != 'pull') {
        final descriptors = <String, SyncShardDescriptor>{
          ...remote.manifest?.shards ?? const {},
        };
        final uploads =
            <
              ({
                String name,
                SyncShard shard,
                SyncShardDescriptor? previous,
                String path,
              })
            >[];
        for (final name in enabled) {
          if (mode == 'merge' &&
              incomplete.contains(name) &&
              !remote.shards.containsKey(name)) {
            continue;
          }
          final shard = merged[name]!;
          final previous = descriptors[name];
          if (previous?.hash == shard.hash) continue;
          uploads.add((
            name: name,
            shard: shard,
            previous: previous,
            path: 'chunks/${shard.hash}/$name.json.gz',
          ));
        }
        final manifestChanged = remote.manifest == null || uploads.isNotEmpty;
        if (manifestChanged &&
            remote.manifest != null &&
            (remote.etag == null ||
                remote.etag!.isEmpty ||
                remote.etag!.startsWith('W/'))) {
          throw WebDavException(tr('WebDAV 未提供有效 ETag，无法安全合并同步'));
        }
        for (final upload in uploads) {
          if (!prepared.contains(upload.path)) {
            try {
              await client.uploadBytes(
                '$root/${upload.path}',
                upload.shard.encodeGzip(),
                ifNoneMatch: '*',
              );
            } on WebDavException catch (failure) {
              if (failure.statusCode != HttpStatus.preconditionFailed) rethrow;
              final existing = await client.downloadBytes(
                '$root/${upload.path}',
              );
              if (existing.bytes == null) rethrow;
              SyncShard.decodeGzip(
                upload.name,
                existing.bytes!,
                expectedHash: upload.shard.hash,
                now: _clock(),
              );
            }
            prepared.add(upload.path);
          }
          if (!_currentEpoch(epoch)) {
            return const WebDavSyncResult(skipped: true);
          }
          descriptors[upload.name] = SyncShardDescriptor(
            hash: upload.shard.hash,
            version: minSyncVersion(upload.previous?.version),
            clock: cursor.tick(upload.shard.modifiedClock),
            nodeId: node,
            path: upload.path,
          );
        }
        if (manifestChanged) {
          final manifest = SyncManifest(
            shards: descriptors,
            clock: cursor.tick(),
            nodeId: node,
          );
          try {
            etag = await client.upload(
              '$root/manifest.json',
              manifest.encode(),
              ifMatch: remote.manifest == null ? null : remote.etag,
              ifNoneMatch: remote.manifest == null ? '*' : null,
            );
          } on WebDavException catch (failure) {
            if (failure.statusCode == HttpStatus.preconditionFailed &&
                attempt < 3) {
              continue;
            }
            rethrow;
          }
          uploaded = true;
          final activePaths = {
            for (final descriptor in descriptors.values) descriptor.path,
          };
          final remainingRetired = <String>[];
          final retiredSeen = <String>{};
          for (final oldPath in _retiredChunks) {
            if (!_syncChunkPathPattern.hasMatch(oldPath) ||
                activePaths.contains(oldPath) ||
                !retiredSeen.add(oldPath)) {
              continue;
            }
            if (!_currentEpoch(epoch)) break;
            try {
              await client.delete('$root/$oldPath');
            } catch (_) {
              remainingRetired.add(oldPath);
            }
          }
          for (final entry
              in remote.manifest?.shards.entries ??
                  const <MapEntry<String, SyncShardDescriptor>>[]) {
            final previousPath = entry.value.path;
            final currentPath = descriptors[entry.key]?.path;
            if (previousPath != currentPath &&
                _syncChunkPathPattern.hasMatch(previousPath) &&
                !activePaths.contains(previousPath) &&
                retiredSeen.add(previousPath)) {
              remainingRetired.add(previousPath);
            }
          }
          if (remainingRetired.length > _maxRetiredChunks) {
            nextRetired = remainingRetired.sublist(
              remainingRetired.length - _maxRetiredChunks,
            );
          } else {
            nextRetired = remainingRetired;
          }
        }
      }
      if (!_currentEpoch(epoch)) return const WebDavSyncResult(skipped: true);
      var appliedTarget = merged;
      var applyLocal = rawLocal;
      if (_localMutationSeq != exportedSequence) {
        applyLocal = await _exportV2(node, epoch, enabled);
        appliedTarget = {...merged};
        for (final name in enabled) {
          if (recovering.contains(name)) {
            appliedTarget[name] = _restoreShard(
              remote.shards[name]!,
              applyLocal[name]!,
              baseline[name] ?? const {},
            );
            continue;
          }
          final pendingBase = {
            for (final entry in local[name]!.fields.entries)
              entry.key: SyncBaselineEntry(
                entry.value.fingerprint,
                entry.value.clock,
              ),
          };
          final latest = stampSyncShard(
            applyLocal[name]!,
            pendingBase,
            cursor,
            inferDeletions: mode == 'push' || !incomplete.contains(name),
          );
          appliedTarget[name] = mergeSyncShards(
            latest,
            merged[name]!,
            baseline: pendingBase,
          );
        }
      }
      final downloaded = await _applyV2(
        appliedTarget,
        applyLocal,
        enabled,
        mode == 'push'
            ? incomplete
            : incomplete.intersection(remote.shards.keys.toSet()),
        epoch,
      );
      if (!_currentEpoch(epoch)) return const WebDavSyncResult(skipped: true);
      final nextBaseline = <String, Map<String, SyncBaselineEntry>>{
        ...baseline,
        for (final name in enabled)
          if (mode == 'push' ||
              !incomplete.contains(name) ||
              remote.shards.containsKey(name))
            name: {
              for (final entry in merged[name]!.fields.entries)
                entry.key: SyncBaselineEntry(
                  entry.value.fingerprint,
                  entry.value.clock,
                ),
            },
      };
      final saved = await store.saveSyncV2State(scope, {
        'schema': 2,
        'hlc': cursor.clock.toJson(),
        'baseline': {
          for (final entry in nextBaseline.entries)
            entry.key: {
              for (final field in entry.value.entries)
                field.key: field.value.toJson(),
            },
        },
        if (nextRetired.isNotEmpty) 'retiredChunks': nextRetired,
      }, epoch: epoch);
      if (!saved || !_currentEpoch(epoch)) {
        return const WebDavSyncResult(skipped: true);
      }
      _baseline = nextBaseline;
      _hybridClock = cursor.clock;
      _retiredChunks = nextRetired;
      _etag = etag;
      _etagProfile = scope;
      if (_localMutationSeq == startSequence) {
        _dirty = false;
      } else {
        _dirty = true;
      }
      await _recordSuccess();
      if (downloaded || uploaded) {
        DiaryService.add('[WebDAV V2] 同步完成（$key，拉取：$downloaded，上传：$uploaded）');
      }
      return WebDavSyncResult(downloaded: downloaded, uploaded: uploaded);
    }
    throw WebDavException(tr('云端持续发生并发冲突，请稍后重新同步'));
  }
}

int minSyncVersion(int? previous) => previous == null
    ? 1
    : previous >= 0x7fffffff
    ? 0x7fffffff
    : previous + 1;
