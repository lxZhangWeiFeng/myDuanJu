part of 'local_store.dart';

extension LocalStoreSyncV2 on LocalStore {
  Future<Map<String, Object?>> exportSyncPreferences() async {
    await _writes.catchError((Object _) {});
    if (locked) throw StateError(tr('当前用户已锁定，无法同步'));
    return safeSyncPreferences({
      'playback': {...syncPlaybackDefaults, ...playbackPreferences.toJson()},
      'downloadPreferences': downloadPreferences.toJson(),
    });
  }

  Future<bool> applySyncPreferences(
    Map<String, Object?> data, {
    required int epoch,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch) return;
      final current = {
        'playback': {...syncPlaybackDefaults, ...playbackPreferences.toJson()},
        'downloadPreferences': downloadPreferences.toJson(),
      };
      final safe = safeSyncPreferences(data, base: current);
      final settings = {
        ..._userSettings,
        'playback': safe['playback'],
        'downloadPreferences': safe['downloadPreferences'],
      };
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      applied = true;
      _notify({_StoreChannel.preferences});
    });
    return applied;
  }

  Future<Map<String, Object?>> exportSyncSources({
    bool includeSubscriptions = true,
  }) async {
    await _writes.catchError((Object _) {});
    if (locked) throw StateError(tr('当前用户已锁定，无法同步'));
    List<Object?> repositories = const [];
    if (includeSubscriptions) {
      if (_moduleBackup != null) {
        try {
          repositories = (await _moduleBackup.load())
              .map((repository) => repository.toJson())
              .toList();
        } catch (_) {}
      } else {
        repositories = _list(
          _settings['moduleRepositories'] ?? _settings[_pendingRepositories],
        );
      }
    }
    return {
      'sourceSwitches': _limitSourceSwitches(_sourceSwitches),
      'sourceOrder': sourceOrder,
      'pinnedSources': pinnedSources.toList(),
      'sourceGroups': _sourceGroups,
      'moduleRepositories': [
        for (final row in repositories) ?safeSyncRepository(row),
      ],
    };
  }

  Future<bool> applySyncSources(
    Map<String, Object?> data, {
    required int epoch,
    bool applySubscriptions = true,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch || !profile.admin) return;
      final settings = <String, Object?>{..._settings};
      final switches = data['sourceSwitches'];
      if (switches is Map) {
        final valid = <String, bool>{
          for (final entry in switches.entries)
            if (entry.key is String &&
                validSourceId(entry.key as String) &&
                entry.value is bool)
              entry.key as String: entry.value as bool,
        };
        settings['sourceSwitches'] = _limitSourceSwitches(
          valid.length == switches.length
              ? valid
              : {..._sourceSwitches, ...valid},
        );
      }
      final groups = data['sourceGroups'];
      if (groups is Map) {
        final valid = <String, String>{
          for (final entry in groups.entries)
            if (entry.key is String &&
                validSourceId(entry.key as String) &&
                entry.value is String &&
                (entry.value as String).characters.length <=
                    sourceGroupNameLimit)
              entry.key as String: (entry.value as String).trim(),
        };
        settings['sourceGroups'] = valid.length == groups.length
            ? valid
            : {..._sourceGroups, ...valid};
      }
      for (final name in const ['sourceOrder', 'pinnedSources']) {
        final values = data[name];
        if (values is! List) continue;
        final valid = _limitedSourceIds(values.whereType<String>()).toList();
        settings[name] = valid.length == values.length
            ? valid
            : _limitedSourceIds([
                ..._list(_settings[name]).whereType<String>(),
                ...valid,
              ]).toList();
      }
      final rows = data['moduleRepositories'];
      if (applySubscriptions && rows is List) {
        final repositories = <ModuleRepository>[
          for (final row in rows.take(customModuleRepositoryLimit))
            if (safeSyncRepository(row) case final repository?)
              ModuleRepository.fromJson(Map<String, dynamic>.from(repository)),
        ];
        if (_moduleBackup != null) {
          await _moduleBackup.save(repositories);
        } else {
          settings[_pendingRepositories] = repositories
              .map((repository) => repository.toJson())
              .toList();
        }
      }
      await _write(_settingsFile, settings);
      _settings = settings;
      SourceSite.arrange(sourceOrder);
      applied = true;
      _notify({
        _StoreChannel.source,
        _StoreChannel.history,
        _StoreChannel.follow,
      });
    });
    return applied;
  }

  Future<void> markSyncShardsRestored(
    Set<String> shards, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch || !_incompleteShards.any(shards.contains)) {
      return;
    }
    final remaining = _incompleteShards.difference(shards);
    await _write(_userFile(_current, 'syncIncomplete'), remaining.toList());
    _incompleteShards = remaining;
    if (shards.contains('sources')) _sourcesIncomplete = false;
  });

  Future<Map<String, Object?>> readSyncV2State(
    String scope, {
    required int epoch,
  }) async {
    if (locked ||
        epoch != _epoch ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(scope)) {
      return {};
    }
    try {
      final raw = await _persistence.read(
        _userFile(_current, 'sync-v2-$scope'),
      );
      if (raw is Map &&
          raw['schema'] == 2 &&
          utf8.encode(jsonEncode(raw)).length <= webDavMaxShardBytes) {
        return Map<String, Object?>.from(raw);
      }
    } catch (_) {}
    return {};
  }

  Future<bool> saveSyncV2State(
    String scope,
    Map<String, Object?> state, {
    required int epoch,
  }) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(scope) ||
        utf8.encode(jsonEncode(state)).length > webDavMaxShardBytes) {
      return false;
    }
    var saved = false;
    await _queue(() async {
      if (locked || epoch != _epoch) return;
      await _write(_userFile(_current, 'sync-v2-$scope'), state);
      saved = true;
    });
    return saved;
  }
}
