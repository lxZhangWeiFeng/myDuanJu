part of 'webdav_sync_data.dart';

SyncShard createTelegramSyncShard(TelegramStore data, String nodeId) {
  final clock = HybridClock(physicalMs: 0, nodeId: nodeId);
  return SyncShard('channels', {
    for (final group in data.groups)
      'groups/${group.id}': SyncField(group.toJson(), clock),
    for (final entry in data.preferences.entries)
      'preferences/${entry.key}': SyncField(entry.value.toJson(), clock),
    for (final bookmark in data.bookmarks)
      'bookmarks/${bookmark.id}': SyncField(bookmark.toJson(), clock),
  });
}

bool validTelegramSyncField(String key, SyncField field) {
  final parts = key.split('/');
  if (parts.length != 2) return false;
  final validId = switch (parts[0]) {
    'groups' => RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(parts[1]),
    'preferences' => RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(parts[1]),
    'bookmarks' => RegExp(
      r'^[1-9][0-9]{0,18}:[1-9][0-9]{0,9}$',
    ).hasMatch(parts[1]),
    _ => false,
  };
  if (!validId || field.deleted) return validId;
  final json = Map<String, dynamic>.from(field.value as Map);
  final Map<String, dynamic> clean;
  switch (parts[0]) {
    case 'groups':
      final group = ChannelGroup.fromJson(json);
      if (group.id != parts[1]) return false;
      clean = group.toJson();
    case 'preferences':
      final preference = ChannelPreference.fromJson(json);
      if (preference.subscription case final channel?
          when channel.channelId.toString() != parts[1]) {
        return false;
      }
      clean = preference.toJson();
    case 'bookmarks':
      final bookmark = ChannelBookmark.fromJson(json);
      if (bookmark.id != parts[1]) return false;
      clean = bookmark.toJson();
    default:
      return false;
  }
  return canonicalSyncJson(clean) == canonicalSyncJson(json);
}

TelegramStore telegramStoreFromShard(SyncShard shard) {
  final groups = <Map<String, dynamic>>[];
  final preferences = <String, Object?>{};
  final bookmarks = <Map<String, dynamic>>[];
  for (final entry in shard.fields.entries) {
    if (entry.value.deleted) continue;
    final parts = entry.key.split('/');
    final json = Map<String, dynamic>.from(entry.value.value as Map);
    switch (parts[0]) {
      case 'groups':
        groups.add(ChannelGroup.fromJson(json).toJson());
      case 'preferences':
        preferences[parts[1]] = ChannelPreference.fromJson(json).toJson();
      case 'bookmarks':
        bookmarks.add(ChannelBookmark.fromJson(json).toJson());
    }
  }
  groups.sort((a, b) {
    final order = (a['order'] as int).compareTo(b['order'] as int);
    return order != 0
        ? order
        : (a['id'] as String).compareTo(b['id'] as String);
  });
  if (groups.length > 100) groups.removeRange(100, groups.length);
  final preferenceIds = preferences.keys.toList()
    ..sort((a, b) => int.parse(a).compareTo(int.parse(b)));
  final retainedIds = preferenceIds.take(10000).toSet();
  final droppedIds = preferences.keys
      .where((id) => !retainedIds.contains(id))
      .toSet();
  preferences.removeWhere((id, _) => droppedIds.contains(id));
  bookmarks.removeWhere(
    (bookmark) => droppedIds.contains(
      ((bookmark['message'] as Map)['channelId'] as int).toString(),
    ),
  );
  bookmarks.sort((a, b) {
    final date = (b['createdAt'] as int).compareTo(a['createdAt'] as int);
    if (date != 0) return date;
    final left = a['message'] as Map, right = b['message'] as Map;
    final channel = (left['channelId'] as int).compareTo(
      right['channelId'] as int,
    );
    return channel != 0
        ? channel
        : (left['id'] as int).compareTo(right['id'] as int);
  });
  if (bookmarks.length > 2000) bookmarks.removeRange(2000, bookmarks.length);
  final known = {for (final group in groups) group['id']};
  for (final id in preferences.keys.toList()) {
    final preference = ChannelPreference.fromJson(
      Map<String, dynamic>.from(preferences[id] as Map),
    );
    if (preference.groupId.isNotEmpty && !known.contains(preference.groupId)) {
      preferences[id] = preference.copyWith(groupId: '').toJson();
    }
  }
  return TelegramStore.fromJson({
    'schema': 1,
    'groups': groups,
    'preferences': preferences,
    'bookmarks': bookmarks,
  });
}
