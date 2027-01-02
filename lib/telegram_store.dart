import 'dart:convert';

import 'telegram_models.dart';

class TelegramStore {
  const TelegramStore({
    this.groups = const [],
    this.preferences = const {},
    this.bookmarks = const [],
    this.vaultSalt = '',
    this.vaultPinHash = '',
  });
  final List<ChannelGroup> groups;
  final Map<int, ChannelPreference> preferences;
  final List<ChannelBookmark> bookmarks;
  final String vaultSalt, vaultPinHash;

  ChannelPreference preference(int channelId) =>
      preferences[channelId] ?? const ChannelPreference();
  bool groupVisible(String id) =>
      id.isEmpty ||
      groups.where((group) => group.id == id).firstOrNull?.visible == true;

  TelegramStore copyWith({
    List<ChannelGroup>? groups,
    Map<int, ChannelPreference>? preferences,
    List<ChannelBookmark>? bookmarks,
    String? vaultSalt,
    String? vaultPinHash,
  }) => TelegramStore(
    groups: List.unmodifiable(groups ?? this.groups),
    preferences: Map.unmodifiable(preferences ?? this.preferences),
    bookmarks: List.unmodifiable(bookmarks ?? this.bookmarks),
    vaultSalt: vaultSalt ?? this.vaultSalt,
    vaultPinHash: vaultPinHash ?? this.vaultPinHash,
  );

  Map<String, dynamic> toJson({bool includeVaultLock = true}) => {
    'schema': 1,
    'groups': [for (final group in groups) group.toJson()],
    'preferences': {
      for (final entry in preferences.entries)
        entry.key.toString(): entry.value.toJson(),
    },
    'bookmarks': [for (final bookmark in bookmarks) bookmark.toJson()],
    if (includeVaultLock) 'vaultSalt': vaultSalt,
    if (includeVaultLock) 'vaultPinHash': vaultPinHash,
  };

  factory TelegramStore.fromJson(Map<String, dynamic> json) {
    if (json['schema'] != 1 ||
        utf8.encode(jsonEncode(json)).length > 4 * 1024 * 1024) {
      throw const FormatException('Invalid Telegram store schema or size');
    }
    final groups = [
      for (final value in json['groups'] as List)
        ChannelGroup.fromJson(Map<String, dynamic>.from(value as Map)),
    ];
    final preferences = <int, ChannelPreference>{};
    for (final entry in (json['preferences'] as Map).entries) {
      final id = int.parse(entry.key as String);
      if (id <= 0) throw const FormatException('Invalid Telegram channel ID');
      preferences[id] = ChannelPreference.fromJson(
        Map<String, dynamic>.from(entry.value as Map),
      );
      final channel = preferences[id]!.subscription;
      if (channel != null && channel.channelId != id) {
        throw const FormatException('Telegram subscription ID mismatch');
      }
    }
    final bookmarks = [
      for (final value in json['bookmarks'] as List)
        ChannelBookmark.fromJson(Map<String, dynamic>.from(value as Map)),
    ];
    final groupIds = groups.map((group) => group.id).toSet();
    if (preferences.values.any(
      (preference) =>
          preference.groupId.isNotEmpty &&
          !groupIds.contains(preference.groupId),
    )) {
      throw const FormatException('Unknown Telegram group');
    }
    final salt = json['vaultSalt'] as String? ?? '';
    final hash = json['vaultPinHash'] as String? ?? '';
    if (groups.length > 100 ||
        preferences.length > 10000 ||
        bookmarks.length > 2000 ||
        groups.map((group) => group.id).toSet().length != groups.length ||
        bookmarks.map((bookmark) => bookmark.id).toSet().length !=
            bookmarks.length ||
        salt.isEmpty != hash.isEmpty ||
        salt.isNotEmpty &&
            (!RegExp(r'^[a-f0-9]{32}$').hasMatch(salt) ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash))) {
      throw const FormatException('Invalid Telegram store records');
    }
    return TelegramStore(
      groups: List.unmodifiable(groups),
      preferences: Map.unmodifiable(preferences),
      bookmarks: List.unmodifiable(bookmarks),
      vaultSalt: salt,
      vaultPinHash: hash,
    );
  }
}
