part of 'webdav_sync_data.dart';

const webDavMaxShardBytes = 16 * 1024 * 1024;
const webDavMaxManifestBytes = 256 * 1024;
const webDavShardNames = {'history', 'follows', 'prefs', 'sources', 'channels'};
const _maxSyncFields = 50000;
const _maxClockDriftMs = 5 * 60 * 1000;

String canonicalSyncJson(Object? value) =>
    jsonEncode(_canonicalSyncValue(value));

Object? _canonicalSyncValue(Object? value) {
  if (value is Map) {
    final keys = value.keys.whereType<String>().toList()..sort();
    return {for (final key in keys) key: _canonicalSyncValue(value[key])};
  }
  if (value is List) return value.map(_canonicalSyncValue).toList();
  return value;
}

String syncContentHash(Object? value) =>
    sha256.convert(utf8.encode(canonicalSyncJson(value))).toString();

String profileSyncKey(LocalProfile profile) {
  if (profile.admin) return 'admin';
  final name = String.fromCharCodes(
    profile.name.runes.map(
      (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
    ),
  ).trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  return 'user-${sha256.convert(utf8.encode(name)).toString().substring(0, 32)}';
}

class HybridClock implements Comparable<HybridClock> {
  const HybridClock({
    required this.physicalMs,
    this.logical = 0,
    required this.nodeId,
  });
  final int physicalMs;
  final int logical;
  final String nodeId;

  factory HybridClock.fromJson(Object? value) {
    if (value is! Map ||
        value['physicalMs'] is! int ||
        value['logical'] is! int ||
        value['nodeId'] is! String) {
      throw FormatException(tr('云端混合时钟无效'));
    }
    final physical = value['physicalMs'] as int;
    final logical = value['logical'] as int;
    final node = value['nodeId'] as String;
    if (physical < 0 ||
        physical > 8640000000000000 ||
        logical < 0 ||
        logical > 0x7fffffff ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(node)) {
      throw FormatException(tr('云端混合时钟无效'));
    }
    return HybridClock(physicalMs: physical, logical: logical, nodeId: node);
  }

  Map<String, Object> toJson() => {
    'physicalMs': physicalMs,
    'logical': logical,
    'nodeId': nodeId,
  };

  HybridClock bounded(DateTime now) => HybridClock(
    physicalMs: physicalMs.clamp(
      0,
      now.millisecondsSinceEpoch + _maxClockDriftMs,
    ),
    logical: logical,
    nodeId: nodeId,
  );

  HybridClock advance({required DateTime now, HybridClock? remote}) {
    final other = remote?.bounded(now);
    final wall = max(0, now.millisecondsSinceEpoch);
    final physical = max(wall, max(physicalMs, other?.physicalMs ?? 0));
    var nextLogical = physical == physicalMs && physical == other?.physicalMs
        ? max(logical, other!.logical) + 1
        : physical == physicalMs
        ? logical + 1
        : physical == other?.physicalMs
        ? other!.logical + 1
        : 0;
    if (nextLogical > 0x7fffffff) {
      nextLogical = 0;
      return HybridClock(
        physicalMs: physical + 1,
        logical: nextLogical,
        nodeId: nodeId,
      );
    }
    return HybridClock(
      physicalMs: physical,
      logical: nextLogical,
      nodeId: nodeId,
    );
  }

  @override
  int compareTo(HybridClock other) {
    final physical = physicalMs.compareTo(other.physicalMs);
    if (physical != 0) return physical;
    final counter = logical.compareTo(other.logical);
    return counter != 0 ? counter : nodeId.compareTo(other.nodeId);
  }

  @override
  bool operator ==(Object other) =>
      other is HybridClock && compareTo(other) == 0;
  @override
  int get hashCode => Object.hash(physicalMs, logical, nodeId);
}

class _BoundedGzipSink implements Sink<List<int>> {
  _BoundedGzipSink(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);
  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) {
      throw FormatException(tr('云端分片解压后过大，已拒绝读取'));
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

Uint8List decodeSyncGzip(
  List<int> bytes, {
  int maxBytes = webDavMaxShardBytes,
}) {
  if (bytes.length > webDavMaxSyncBytes ||
      bytes.length < 18 ||
      bytes[0] != 0x1f ||
      bytes[1] != 0x8b) {
    throw FormatException(tr('云端 Gzip 分片无效或过大'));
  }
  final output = _BoundedGzipSink(maxBytes);
  final decoder = gzip.decoder.startChunkedConversion(output);
  try {
    for (var offset = 0; offset < bytes.length; offset += 512) {
      decoder.add(bytes.sublist(offset, min(bytes.length, offset + 512)));
    }
    decoder.close();
    return output.bytes.takeBytes();
  } on FormatException {
    rethrow;
  } catch (_) {
    throw FormatException(tr('云端 Gzip 分片无法解压'));
  }
}

class SyncField {
  const SyncField(this.value, this.clock, {this.deleted = false});
  final Object? value;
  final HybridClock clock;
  final bool deleted;
  String get fingerprint =>
      syncContentHash({'value': value, 'deleted': deleted});
  Map<String, Object?> toJson() => {
    'value': value,
    'hlc': clock.toJson(),
    if (deleted) 'deleted': true,
  };
  SyncField withClock(HybridClock next) =>
      SyncField(value, next, deleted: deleted);
}

class SyncBaselineEntry {
  const SyncBaselineEntry(this.fingerprint, this.clock);
  final String fingerprint;
  final HybridClock clock;
  Map<String, Object> toJson() => {'hash': fingerprint, 'hlc': clock.toJson()};
}

typedef SyncBaseline = Map<String, Map<String, SyncBaselineEntry>>;

SyncBaseline decodeSyncBaseline(Object? raw) {
  final result = <String, Map<String, SyncBaselineEntry>>{};
  if (raw is! Map) return result;
  var count = 0;
  for (final name in webDavShardNames) {
    final fields = raw[name];
    if (fields is! Map) continue;
    final records = <String, SyncBaselineEntry>{};
    for (final entry in fields.entries) {
      if (++count > _maxSyncFields * 2) return result;
      if (entry.key is! String ||
          (entry.key as String).length > 1024 ||
          entry.value is! Map) {
        continue;
      }
      final value = entry.value as Map;
      if (value['hash'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['hash'] as String)) {
        continue;
      }
      try {
        records[entry.key as String] = SyncBaselineEntry(
          value['hash'] as String,
          HybridClock.fromJson(value['hlc']),
        );
      } catch (_) {}
    }
    result[name] = records;
  }
  return result;
}

class SyncShard {
  SyncShard(this.name, Map<String, SyncField> fields)
    : fields = Map.unmodifiable(fields);
  final String name;
  final Map<String, SyncField> fields;

  Map<String, Object> toJson() => {
    'schema': 2,
    'category': name,
    'records': {
      for (final entry in fields.entries) entry.key: entry.value.toJson(),
    },
  };
  String get content => canonicalSyncJson(toJson());
  String get hash => sha256.convert(utf8.encode(content)).toString();
  HybridClock get modifiedClock => fields.values.fold(
    const HybridClock(physicalMs: 0, nodeId: 'legacy'),
    (clock, field) => field.clock.compareTo(clock) > 0 ? field.clock : clock,
  );

  Uint8List encodeGzip() {
    final raw = utf8.encode(content);
    if (raw.length > webDavMaxShardBytes) {
      throw StateError(tr('同步分片超过 16 MiB 上限，请先整理记录'));
    }
    final encoded = gzip.encode(raw);
    if (encoded.length > webDavMaxSyncBytes) {
      throw StateError(tr('压缩同步分片超过 8 MiB 上限'));
    }
    return Uint8List.fromList(encoded);
  }

  factory SyncShard.decodeGzip(
    String name,
    List<int> bytes, {
    String? expectedHash,
    DateTime? now,
  }) {
    final raw = decodeSyncGzip(bytes);
    if (expectedHash != null &&
        sha256.convert(raw).toString() != expectedHash) {
      throw FormatException(tr('云端同步分片哈希不匹配，请重试'));
    }
    final decoded = jsonDecode(utf8.decode(raw));
    if (!webDavShardNames.contains(name) ||
        decoded is! Map ||
        decoded['schema'] != 2 ||
        decoded['category'] != name ||
        decoded['records'] is! Map) {
      throw FormatException(tr('云端同步分片格式无效'));
    }
    final records = decoded['records'] as Map;
    if (records.length > _maxSyncFields) {
      throw FormatException(tr('云端同步分片记录过多'));
    }
    final fields = <String, SyncField>{};
    for (final entry in records.entries) {
      if (entry.key is! String ||
          (entry.key as String).length > 1024 ||
          entry.value is! Map) {
        continue;
      }
      final value = entry.value as Map;
      try {
        final clock = HybridClock.fromJson(
          value['hlc'],
        ).bounded(now ?? DateTime.now());
        final field = SyncField(
          value['value'],
          clock,
          deleted: value['deleted'] == true,
        );
        if (_validSyncField(name, entry.key as String, field)) {
          fields[entry.key as String] = field;
        }
      } catch (_) {}
    }
    return SyncShard(name, fields);
  }
}

bool _validSyncField(String category, String key, SyncField field) {
  final slash = key.indexOf('/');
  final prefix = slash < 0 ? key : key.substring(0, slash);
  final allowed = switch (category) {
    'history' => {'history'},
    'follows' => {'favorites', 'followStates', 'searches'},
    'prefs' => {'playback', 'skipRules', 'downloadPreferences'},
    'channels' => {'groups', 'preferences', 'bookmarks'},
    'sources' => {
      'sourceSwitches',
      'sourceOrder',
      'sourceGroups',
      'pinnedSources',
      'repositories',
    },
    _ => <String>{},
  };
  if (slash <= 0 || !allowed.contains(prefix)) return false;
  if (category == 'channels') return validTelegramSyncField(key, field);
  if (category == 'sources') {
    final id = key.substring(slash + 1);
    if (prefix == 'repositories') {
      return field.deleted || safeSyncRepository(field.value) != null;
    }
    if (!validSourceId(id)) return false;
    if (field.deleted) return true;
    return switch (prefix) {
      'sourceSwitches' || 'pinnedSources' => field.value is bool,
      'sourceOrder' =>
        field.value is int &&
            (field.value as int) >= 0 &&
            (field.value as int) < 1000,
      'sourceGroups' =>
        field.value is String && (field.value as String).runes.length <= 24,
      _ => false,
    };
  }
  if (category == 'prefs') {
    final parts = key.split('/');
    final id = Uri.decodeComponent(parts[1]);
    if (prefix == 'playback') {
      if (!syncPlaybackDefaults.containsKey(id) || id == 'skipRules') {
        return false;
      }
      if (parts.length == 3 &&
          (id != 'videoAdjustments' ||
              !(syncPlaybackDefaults[id] as Map).containsKey(parts[2]))) {
        return false;
      }
      if (id == 'danmakuServerUrl' &&
          !field.deleted &&
          field.value is String &&
          (field.value as String).isNotEmpty &&
          !safeSyncUrl(field.value as String)) {
        return false;
      }
      return parts.length <= 3;
    }
    if (prefix == 'downloadPreferences') {
      return parts.length == 2 &&
          const DownloadPreferences().toJson().containsKey(id);
    }
    if (prefix == 'skipRules') {
      return id.length <= 512 &&
          parts.length == 3 &&
          {'introSeconds', 'outroSeconds'}.contains(parts[2]) &&
          (field.deleted || field.value is int);
    }
  }
  return category != 'prefs';
}

class SyncShardDescriptor {
  const SyncShardDescriptor({
    required this.hash,
    required this.version,
    required this.clock,
    required this.nodeId,
    required this.path,
  });
  final String hash;
  final int version;
  final HybridClock clock;
  final String nodeId;
  final String path;
  Map<String, Object> toJson() => {
    'hash': hash,
    'version': version,
    'hlc': clock.toJson(),
    'nodeId': nodeId,
    'path': path,
  };
}

class SyncManifest {
  const SyncManifest({
    required this.shards,
    required this.clock,
    required this.nodeId,
  });
  final Map<String, SyncShardDescriptor> shards;
  final HybridClock clock;
  final String nodeId;
  String encode() => canonicalSyncJson({
    'schema': 2,
    'nodeId': nodeId,
    'hlc': clock.toJson(),
    'shards': {
      for (final entry in shards.entries)
        '${entry.key}.json.gz': entry.value.toJson(),
    },
  });

  factory SyncManifest.decode(String raw) {
    if (utf8.encode(raw).length > webDavMaxManifestBytes) {
      throw FormatException(tr('云端同步清单过大'));
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map ||
        decoded['schema'] != 2 ||
        decoded['shards'] is! Map ||
        decoded['nodeId'] is! String) {
      throw FormatException(tr('云端同步清单格式无效'));
    }
    final clock = HybridClock.fromJson(decoded['hlc']);
    final node = decoded['nodeId'] as String;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(node)) {
      throw FormatException(tr('云端混合时钟无效'));
    }
    final shards = <String, SyncShardDescriptor>{};
    for (final name in webDavShardNames) {
      final data =
          (decoded['shards'] as Map)['$name.json.gz'] ??
          (decoded['shards'] as Map)[name];
      if (data == null) continue;
      if (data is! Map ||
          data['hash'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(data['hash'] as String) ||
          data['version'] is! int ||
          (data['version'] as int) < 1 ||
          (data['version'] as int) > 0x7fffffff) {
        throw FormatException(tr('云端同步清单格式无效'));
      }
      final hash = data['hash'] as String;
      final path = data['path'] is String
          ? data['path'] as String
          : '$name.json.gz';
      if (path != '$name.json.gz' && path != 'chunks/$hash/$name.json.gz') {
        throw FormatException(tr('远程同步文件路径无效'));
      }
      final modified = HybridClock.fromJson(data['hlc']);
      final device = data['nodeId'] is String
          ? data['nodeId'] as String
          : modified.nodeId;
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(device)) {
        throw FormatException(tr('云端混合时钟无效'));
      }
      shards[name] = SyncShardDescriptor(
        hash: hash,
        version: data['version'] as int,
        clock: modified,
        nodeId: device,
        path: path,
      );
    }
    return SyncManifest(shards: shards, clock: clock, nodeId: node);
  }
}

class SyncClockCursor {
  SyncClockCursor(this.clock, this.now);
  HybridClock clock;
  final DateTime now;
  HybridClock tick([HybridClock? remote]) =>
      clock = clock.advance(now: now, remote: remote);
}

SyncShard stampSyncShard(
  SyncShard local,
  Map<String, SyncBaselineEntry> baseline,
  SyncClockCursor cursor, {
  bool inferDeletions = true,
}) {
  final fields = <String, SyncField>{};
  for (final entry in local.fields.entries) {
    final old = baseline[entry.key];
    final field = entry.value;
    final unchanged =
        old?.fingerprint == field.fingerprint &&
        !(entry.key.endsWith('/*') &&
            old != null &&
            field.clock.compareTo(old.clock) > 0);
    final clock = unchanged
        ? old!.clock
        : old != null ||
              field.clock.physicalMs == 0 && field.clock.nodeId != 'legacy'
        ? cursor.tick(field.clock)
        : field.clock;
    fields[entry.key] = field.withClock(clock);
  }
  if (!inferDeletions) return SyncShard(local.name, fields);
  for (final entry in baseline.entries) {
    if (!fields.containsKey(entry.key)) {
      final deletedHash = syncContentHash({'value': null, 'deleted': true});
      fields[entry.key] = SyncField(
        null,
        entry.value.fingerprint == deletedHash
            ? entry.value.clock
            : cursor.tick(entry.value.clock),
        deleted: true,
      );
    }
  }
  return SyncShard(local.name, fields);
}

SyncShard mergeSyncShards(
  SyncShard local,
  SyncShard remote, {
  Map<String, SyncBaselineEntry> baseline = const {},
}) {
  final merged = <String, SyncField>{};
  for (final key in {...local.fields.keys, ...remote.fields.keys}) {
    final left = local.fields[key], right = remote.fields[key];
    if (left == null || right == null) {
      merged[key] = (left ?? right)!;
      continue;
    }
    final base = baseline[key];
    final leftChanged = base?.fingerprint != left.fingerprint;
    final rightChanged = base?.fingerprint != right.fingerprint;
    final compare = left.clock.compareTo(right.clock);
    var winner = leftChanged != rightChanged
        ? (leftChanged ? left : right)
        : compare > 0
        ? left
        : compare < 0
        ? right
        : canonicalSyncJson(
                left.toJson(),
              ).compareTo(canonicalSyncJson(right.toJson())) >=
              0
        ? left
        : right;
    if (!left.deleted &&
        !right.deleted &&
        key.startsWith('followStates/') &&
        left.value is Map &&
        right.value is Map) {
      try {
        winner = SyncField(
          _mergeFollowState(
            FollowState.fromJson(Map<String, dynamic>.from(left.value as Map)),
            FollowState.fromJson(Map<String, dynamic>.from(right.value as Map)),
          ).toJson(),
          winner.clock,
        );
      } catch (_) {}
    }
    if (local.name == 'channels' &&
        key.startsWith('preferences/') &&
        !left.deleted &&
        !right.deleted) {
      final a = ChannelPreference.fromJson(
        Map<String, dynamic>.from(left.value as Map),
      );
      final b = ChannelPreference.fromJson(
        Map<String, dynamic>.from(right.value as Map),
      );
      final preference = ChannelPreference.fromJson(
        Map<String, dynamic>.from(winner.value as Map),
      );
      winner = SyncField(
        preference
            .copyWith(
              lastReadMessageId: max(a.lastReadMessageId, b.lastReadMessageId),
            )
            .toJson(),
        winner.clock,
      );
    }
    merged[key] = winner;
  }
  for (final prefix in const ['history', 'searches']) {
    final cleared = merged['$prefix/*'];
    if (cleared == null || cleared.clock.physicalMs == 0) continue;
    for (final key in merged.keys.toList()) {
      final field = merged[key]!;
      if (key != '$prefix/*' &&
          key.startsWith('$prefix/') &&
          !field.deleted &&
          field.clock.compareTo(cleared.clock) <= 0) {
        merged[key] = SyncField(null, cleared.clock, deleted: true);
      }
    }
  }
  return SyncShard(local.name, merged);
}

Map<String, Object?> get syncPlaybackDefaults => {
  ...const PlaybackPreferences().toJson(),
  'androidEngine': 'exoplayer',
  'autoSkip': false,
  'skipRules': <String, Object?>{},
  'volumeBoost': false,
  'keepPlayingOnExit': false,
  'preopen': null,
};

Map<String, Object?> safeSyncPreferences(
  Object? raw, {
  Map<String, Object?>? base,
}) {
  final current =
      base ??
      {
        'playback': syncPlaybackDefaults,
        'downloadPreferences': const DownloadPreferences().toJson(),
      };
  final playback = <String, dynamic>{
    ...syncPlaybackDefaults,
    ...Map<String, dynamic>.from(current['playback'] as Map? ?? {}),
  };
  final download = <String, dynamic>{
    ...const DownloadPreferences().toJson(),
    ...Map<String, dynamic>.from(current['downloadPreferences'] as Map? ?? {}),
  };
  if (raw is Map) {
    final incomingPlayback = raw['playback'];
    if (incomingPlayback is Map) {
      for (final entry in incomingPlayback.entries.take(100)) {
        final key = entry.key;
        if (key is! String || !syncPlaybackDefaults.containsKey(key)) continue;
        final value = entry.value;
        final expected = syncPlaybackDefaults[key];
        if (expected is bool && value is! bool ||
            expected is int && value is! int ||
            expected is num && (value is! num || !value.isFinite) ||
            expected is String && (value is! String || value.length > 2048) ||
            expected is List && value is! List ||
            expected is Map && value is! Map ||
            key == 'preopen' && value != null && value is! bool) {
          continue;
        }
        if (key == 'danmakuServerUrl' &&
            value is String &&
            value.isNotEmpty &&
            !safeSyncUrl(value)) {
          continue;
        }
        if (key == 'skipRules' && value is Map) {
          playback[key] = {
            for (final rule in value.entries.take(2000))
              if (rule.key is String &&
                  (rule.key as String).length <= 512 &&
                  rule.value is Map &&
                  ((rule.value as Map)['introSeconds'] == null ||
                      (rule.value as Map)['introSeconds'] is int) &&
                  ((rule.value as Map)['outroSeconds'] == null ||
                      (rule.value as Map)['outroSeconds'] is int))
                rule.key as String: SkipRule.fromJson(
                  rule.value as Map,
                ).toJson(),
          };
          continue;
        }
        try {
          final decoded = PlaybackPreferences.fromJson({
            ...playback,
            key: value,
          }).toJson();
          playback[key] = decoded[key] ?? syncPlaybackDefaults[key];
        } catch (_) {}
      }
    }
    final incomingDownload = raw['downloadPreferences'];
    if (incomingDownload is Map) {
      for (final entry in incomingDownload.entries) {
        if (entry.key is! String || !download.containsKey(entry.key)) continue;
        try {
          download[entry.key as String] = DownloadPreferences.fromJson({
            ...download,
            entry.key as String: entry.value,
          }).toJson()[entry.key];
        } catch (_) {}
      }
    }
  }
  final rules = playback['skipRules'];
  if (rules is Map) {
    playback['skipRules'] = {
      for (final entry in rules.entries.take(2000))
        if (entry.key is String &&
            (entry.key as String).length <= 512 &&
            entry.value is Map)
          entry.key as String: SkipRule.fromJson(entry.value as Map).toJson(),
    };
  }
  return {'playback': playback, 'downloadPreferences': download};
}

bool safeSyncUrl(String raw) {
  final uri = Uri.tryParse(raw);
  if (raw.length > 2048 ||
      uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      RegExp(r'[\x00-\x20\\]').hasMatch(raw)) {
    return false;
  }
  return !uri.queryParameters.keys.any(
    (key) => RegExp(
      r'^(password|passwd|username|user|token|access_token|api_key|apikey|authorization|auth|credential|secret)$',
      caseSensitive: false,
    ).hasMatch(key),
  );
}

Map<String, Object>? safeSyncRepository(Object? raw) {
  if (raw is! Map || raw['url'] is! String || raw['name'] is! String) {
    return null;
  }
  final url = normalizeModuleRepositoryUrl(raw['url'] as String),
      name = (raw['name'] as String).trim();
  if (url == null ||
      !safeSyncUrl(url) ||
      name.isEmpty ||
      name.runes.length > 64 ||
      RegExp(r'[\x00\r\n]').hasMatch(name)) {
    return null;
  }
  return {
    'id': 'sync-${syncContentHash(url).substring(0, 24)}',
    'name': name,
    'url': url,
    'enabled': raw['enabled'] is bool ? raw['enabled'] as bool : true,
    'autoUpdate': raw['autoUpdate'] is bool ? raw['autoUpdate'] as bool : true,
    'priority': raw['priority'] is int
        ? (raw['priority'] as int).clamp(-9999, 9999)
        : 0,
  };
}
