part of 'webdav_sync_data.dart';

Map<String, SyncShard> createSyncShards(
  SyncSnapshot snapshot, {
  Map<String, Object?> preferences = const {},
  Map<String, Object?> sources = const {},
  TelegramStore channels = const TelegramStore(),
  required String nodeId,
  required DateTime now,
}) {
  HybridClock legacy(int millis) =>
      HybridClock(physicalMs: max(0, millis), nodeId: 'legacy').bounded(now);
  final history = <String, SyncField>{};
  final follows = <String, SyncField>{};
  for (final entry in snapshot.history) {
    history['history/${Uri.encodeComponent(entry.drama.id)}'] = SyncField(
      entry.toJson(),
      legacy(entry.updatedAt.millisecondsSinceEpoch),
    );
  }
  for (final entry in snapshot.meta.historyDeletedAt.entries) {
    final key = 'history/${Uri.encodeComponent(entry.key)}',
        clock = legacy(entry.value);
    if (history[key] == null || history[key]!.clock.compareTo(clock) <= 0) {
      history[key] = SyncField(null, clock, deleted: true);
    }
  }
  if (snapshot.meta.historyClearedAt > 0) {
    history['history/*'] = SyncField(
      snapshot.meta.historyClearedAt,
      legacy(snapshot.meta.historyClearedAt),
      deleted: true,
    );
  }
  for (var index = 0; index < snapshot.favorites.length; index++) {
    final drama = snapshot.favorites[index], id = Uri.encodeComponent(drama.id);
    final clock = legacy(
      snapshot.meta.favoriteUpdatedAt[drama.id] ?? index + 1,
    );
    follows['favorites/$id'] = SyncField(drama.toJson(), clock);
    if (snapshot.followStates[drama.id] case final state?) {
      follows['followStates/$id'] = SyncField(state.toJson(), clock);
    }
  }
  for (final entry in snapshot.meta.favoriteDeletedAt.entries) {
    final id = Uri.encodeComponent(entry.key), clock = legacy(entry.value);
    if (follows['favorites/$id'] == null ||
        follows['favorites/$id']!.clock.compareTo(clock) <= 0) {
      follows['favorites/$id'] = SyncField(null, clock, deleted: true);
      follows['followStates/$id'] = SyncField(null, clock, deleted: true);
    }
  }
  for (var index = 0; index < snapshot.recentSearches.length; index++) {
    final query = snapshot.recentSearches[index], key = recentSearchKey(query);
    follows['searches/${Uri.encodeComponent(key)}'] = SyncField(
      query,
      legacy(
        snapshot.meta.searchUpdatedAt[key] ??
            snapshot.recentSearches.length - index,
      ),
    );
  }
  if (snapshot.recentSearches.isNotEmpty) {
    final latest = snapshot.meta.searchUpdatedAt.values.fold<int>(0, max);
    follows['searches/@order'] = SyncField(
      snapshot.recentSearches.take(webDavMaxRecentSearches).toList(),
      legacy(latest > 0 ? latest : now.millisecondsSinceEpoch),
    );
  }
  for (final entry in snapshot.meta.searchDeletedAt.entries) {
    final key = 'searches/${Uri.encodeComponent(entry.key)}',
        clock = legacy(entry.value);
    if (follows[key] == null || follows[key]!.clock.compareTo(clock) <= 0) {
      follows[key] = SyncField(null, clock, deleted: true);
    }
  }
  if (snapshot.meta.searchClearedAt > 0) {
    follows['searches/*'] = SyncField(
      snapshot.meta.searchClearedAt,
      legacy(snapshot.meta.searchClearedAt),
      deleted: true,
    );
  }
  final prefs = <String, SyncField>{};
  final safe = safeSyncPreferences(preferences);
  final defaults = safeSyncPreferences(const {});
  for (final category in const ['playback', 'downloadPreferences']) {
    final values = safe[category] as Map;
    final defaultValues = defaults[category] as Map;
    for (final entry in values.entries) {
      if (entry.key == 'skipRules') {
        for (final rule in (entry.value as Map).entries) {
          for (final seconds in (rule.value as Map).entries) {
            prefs['skipRules/${Uri.encodeComponent(rule.key as String)}/${seconds.key}'] =
                SyncField(
                  seconds.value,
                  HybridClock(physicalMs: 0, nodeId: nodeId),
                );
          }
        }
      } else if (entry.value is Map) {
        for (final field in (entry.value as Map).entries) {
          final defaultValue = (defaultValues[entry.key] as Map?)?[field.key];
          prefs['$category/${entry.key}/${field.key}'] = SyncField(
            field.value,
            HybridClock(
              physicalMs: 0,
              nodeId:
                  canonicalSyncJson(field.value) ==
                      canonicalSyncJson(defaultValue)
                  ? 'legacy'
                  : nodeId,
            ),
          );
        }
      } else {
        prefs['$category/${entry.key}'] = SyncField(
          entry.value,
          HybridClock(
            physicalMs: 0,
            nodeId:
                canonicalSyncJson(entry.value) ==
                    canonicalSyncJson(defaultValues[entry.key])
                ? 'legacy'
                : nodeId,
          ),
        );
      }
    }
  }
  final sourceFields = <String, SyncField>{};
  for (final category in const ['sourceSwitches', 'sourceGroups']) {
    final values = sources[category];
    if (values is! Map) continue;
    for (final entry in values.entries.take(1000)) {
      if (entry.key is! String ||
          !validSourceId(entry.key as String) ||
          category == 'sourceSwitches' && entry.value is! bool ||
          category == 'sourceGroups' && entry.value is! String) {
        continue;
      }
      sourceFields['$category/${entry.key}'] = SyncField(
        entry.value,
        HybridClock(physicalMs: 0, nodeId: nodeId),
      );
    }
  }
  final order = sources['sourceOrder'];
  if (order is List) {
    for (var index = 0; index < min(order.length, 1000); index++) {
      if (order[index] is String && validSourceId(order[index] as String)) {
        sourceFields['sourceOrder/${order[index]}'] = SyncField(
          index,
          HybridClock(physicalMs: 0, nodeId: nodeId),
        );
      }
    }
  }
  final pinned = sources['pinnedSources'];
  if (pinned is List) {
    for (final id in pinned.take(1000)) {
      if (id is String && validSourceId(id)) {
        sourceFields['pinnedSources/$id'] = SyncField(
          true,
          HybridClock(physicalMs: 0, nodeId: nodeId),
        );
      }
    }
  }
  final repositories = sources['moduleRepositories'];
  if (repositories is List) {
    for (final row in repositories.take(customModuleRepositoryLimit)) {
      final repository = safeSyncRepository(row);
      if (repository != null) {
        sourceFields['repositories/${syncContentHash(repository['url'])}'] =
            SyncField(repository, HybridClock(physicalMs: 0, nodeId: nodeId));
      }
    }
  }
  return {
    'history': SyncShard('history', history),
    'follows': SyncShard('follows', follows),
    'prefs': SyncShard('prefs', prefs),
    'sources': SyncShard('sources', sourceFields),
    'channels': createTelegramSyncShard(channels, nodeId),
  };
}

SyncSnapshot syncSnapshotFromShards(
  Map<String, SyncShard> shards, {
  DateTime? now,
}) {
  shards = {
    for (final entry in shards.entries)
      entry.key: mergeSyncShards(entry.value, SyncShard(entry.key, const {})),
  };
  final history = <WatchEntry>[];
  final favorites = <Drama>[];
  final states = <String, FollowState>{};
  final favoriteUpdated = <String, int>{},
      favoriteDeleted = <String, int>{},
      historyDeleted = <String, int>{},
      searchUpdated = <String, int>{},
      searchDeleted = <String, int>{};
  final searches = <({String query, HybridClock clock})>[];
  List<String>? orderedSearches;
  var historyCleared = 0, searchCleared = 0;
  for (final entry
      in shards['history']?.fields.entries ??
          const <MapEntry<String, SyncField>>[]) {
    final field = entry.value;
    if (entry.key == 'history/*') {
      historyCleared = field.clock.physicalMs;
      continue;
    }
    if (!entry.key.startsWith('history/')) continue;
    final id = Uri.decodeComponent(entry.key.substring(8));
    if (field.deleted) {
      historyDeleted[id] = field.clock.physicalMs;
      continue;
    }
    try {
      history.add(
        WatchEntry.fromJson(Map<String, dynamic>.from(field.value as Map)),
      );
    } catch (_) {}
  }
  for (final entry
      in shards['follows']?.fields.entries ??
          const <MapEntry<String, SyncField>>[]) {
    final field = entry.value;
    if (entry.key == 'searches/@order') {
      if (!field.deleted && field.value is List) {
        orderedSearches = [
          for (final value in (field.value as List).take(
            webDavMaxRecentSearches,
          ))
            if (value is String &&
                value.trim().isNotEmpty &&
                value.runes.length <= webDavMaxSearchRunes)
              value,
        ];
      }
      continue;
    }
    final parts = entry.key.split('/');
    if (parts.length != 2) continue;
    final id = Uri.decodeComponent(parts[1]);
    if (entry.key == 'searches/*') {
      searchCleared = field.clock.physicalMs;
      continue;
    }
    if (field.deleted) {
      if (parts.first == 'favorites') {
        favoriteDeleted[id] = field.clock.physicalMs;
      }
      if (parts.first == 'searches') searchDeleted[id] = field.clock.physicalMs;
      continue;
    }
    try {
      switch (parts.first) {
        case 'favorites':
          final drama = Drama.fromJson(
            Map<String, dynamic>.from(field.value as Map),
          );
          favorites.add(drama);
          favoriteUpdated[drama.id] = field.clock.physicalMs;
        case 'followStates':
          states[id] = FollowState.fromJson(
            Map<String, dynamic>.from(field.value as Map),
          );
        case 'searches':
          if (field.value is String &&
              (field.value as String).trim().isNotEmpty &&
              (field.value as String).runes.length <= webDavMaxSearchRunes) {
            searches.add((query: field.value as String, clock: field.clock));
            searchUpdated[id] = field.clock.physicalMs;
          }
      }
    } catch (_) {}
  }
  history.sort((a, b) {
    final left = shards['history']
        ?.fields['history/${Uri.encodeComponent(a.drama.id)}']
        ?.clock;
    final right = shards['history']
        ?.fields['history/${Uri.encodeComponent(b.drama.id)}']
        ?.clock;
    final order = left != null && right != null
        ? right.compareTo(left)
        : b.updatedAt.compareTo(a.updatedAt);
    return order != 0 ? order : a.drama.id.compareTo(b.drama.id);
  });
  favorites.sort((a, b) {
    final order = (favoriteUpdated[a.id] ?? 0).compareTo(
      favoriteUpdated[b.id] ?? 0,
    );
    return order != 0 ? order : a.id.compareTo(b.id);
  });
  searches.sort((a, b) {
    final order = b.clock.compareTo(a.clock);
    return order != 0 ? order : a.query.compareTo(b.query);
  });
  final ordered = orderedSearches;
  final recentSearches = ordered == null
      ? searches
            .take(webDavMaxRecentSearches)
            .map((entry) => entry.query)
            .toList()
      : [
          ...ordered.where(
            (query) => searches.any(
              (entry) => recentSearchKey(entry.query) == recentSearchKey(query),
            ),
          ),
          ...searches
              .map((entry) => entry.query)
              .where(
                (query) => !ordered.any(
                  (value) => recentSearchKey(value) == recentSearchKey(query),
                ),
              ),
        ].take(webDavMaxRecentSearches).toList();
  return SyncSnapshot(
    history: history.take(webDavMaxHistory).toList(),
    favorites: favorites.take(webDavMaxFavorites).toList(),
    followStates: states,
    recentSearches: recentSearches,
    meta: SyncMeta(
      favoriteUpdatedAt: favoriteUpdated,
      favoriteDeletedAt: favoriteDeleted,
      historyDeletedAt: historyDeleted,
      historyClearedAt: historyCleared,
      searchUpdatedAt: searchUpdated,
      searchDeletedAt: searchDeleted,
      searchClearedAt: searchCleared,
    ),
    updatedAt: now,
  );
}

Map<String, Object?> syncPreferencesFromShard(SyncShard shard) {
  final playback = <String, Object?>{},
      download = <String, Object?>{},
      rules = <String, Map<String, Object?>>{};
  for (final entry in shard.fields.entries) {
    final field = entry.value;
    final parts = entry.key.split('/');
    if (parts.length < 2) continue;
    final key = Uri.decodeComponent(parts[1]);
    if (parts.first == 'skipRules' && parts.length == 3) {
      if (!field.deleted) (rules[key] ??= {})[parts[2]] = field.value;
    } else if (parts.first == 'playback') {
      if (parts.length == 3) {
        final map = playback[key];
        final values = map is Map<String, Object?> ? map : <String, Object?>{};
        playback[key] = values;
        final defaults = syncPlaybackDefaults[key];
        values[parts[2]] = field.deleted
            ? (defaults is Map ? defaults[parts[2]] : null)
            : field.value;
      } else {
        playback[key] = field.deleted ? syncPlaybackDefaults[key] : field.value;
      }
    } else if (parts.first == 'downloadPreferences') {
      download[key] = field.deleted
          ? const DownloadPreferences().toJson()[key]
          : field.value;
    }
  }
  playback['skipRules'] = rules;
  return {'playback': playback, 'downloadPreferences': download};
}

Map<String, Object?> syncSourcesFromShard(SyncShard shard) {
  final switches = <String, bool>{},
      groups = <String, String>{},
      pinned = <String>[],
      order = <({String id, int rank})>[],
      repositories = <Map<String, Object>>[];
  for (final entry in shard.fields.entries) {
    final parts = entry.key.split('/'), field = entry.value;
    if (parts.length != 2 || field.deleted) continue;
    final id = Uri.decodeComponent(parts[1]);
    if (parts[0] != 'repositories' && !validSourceId(id)) continue;
    switch (parts[0]) {
      case 'sourceSwitches':
        if (field.value is bool) switches[id] = field.value as bool;
      case 'sourceGroups':
        if (field.value is String &&
            (field.value as String).runes.length <= 24) {
          groups[id] = field.value as String;
        }
      case 'pinnedSources':
        if (field.value == true) pinned.add(id);
      case 'sourceOrder':
        if (field.value is int &&
            (field.value as int) >= 0 &&
            (field.value as int) < 1000) {
          order.add((id: id, rank: field.value as int));
        }
      case 'repositories':
        final repository = safeSyncRepository(field.value);
        if (repository != null) repositories.add(repository);
    }
  }
  order.sort((a, b) {
    final rank = a.rank.compareTo(b.rank);
    return rank != 0 ? rank : a.id.compareTo(b.id);
  });
  return {
    'sourceSwitches': switches,
    'sourceGroups': groups,
    'pinnedSources': pinned.take(1000).toList(),
    'sourceOrder': order.take(1000).map((entry) => entry.id).toList(),
    'moduleRepositories': repositories
        .take(customModuleRepositoryLimit)
        .toList(),
  };
}
