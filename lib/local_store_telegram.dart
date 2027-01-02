part of 'local_store.dart';

extension LocalStoreTelegram on LocalStore {
  TelegramStore get telegram => locked ? const TelegramStore() : _telegram;
  Listenable get telegramListenable => _telegramChanges;
  bool get channelVaultUnlocked => !locked && _telegramVaultUnlocked;
  int get telegramVaultEpoch => _telegramVaultEpoch;

  bool isChannelRestricted(int id) =>
      !profile.admin &&
      (_adminVaultUnavailable || _adminVaultChannelIds.contains(id));

  void _updateAdminVaultChannels(TelegramStore data) {
    _adminVaultUnavailable = false;
    _adminVaultChannelIds = {
      for (final entry in data.preferences.entries)
        if (entry.value.visibility == ChannelVisibility.vault) entry.key,
    };
  }

  bool _hasVaultData(TelegramStore data) =>
      data.preferences.values.any(
        (preference) => preference.visibility == ChannelVisibility.vault,
      ) ||
      data.bookmarks.any(
        (bookmark) =>
            data.preference(bookmark.message.channelId).visibility ==
            ChannelVisibility.vault,
      );

  Future<void> _changeTelegram(
    TelegramStore Function(TelegramStore) change, {
    bool notifySync = true,
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final next = change(_telegram);
      TelegramStore.fromJson(next.toJson());
      await _write(_userFile(_current, 'channels'), next.toJson());
      _telegram = next;
      if (profile.admin) _updateAdminVaultChannels(next);
      _telegramChanges.emit();
      if (notifySync) _notifySync(immediate: true);
    });
  }

  Future<void> saveChannelPreference(
    int channelId,
    ChannelPreference preference,
  ) => saveChannelPreferences({channelId: preference});

  void _validateChannelPreference(
    TelegramStore data,
    int channelId,
    ChannelPreference preference,
  ) {
    if (channelId <= 0 ||
        preference.groupId.isNotEmpty &&
            !data.groups.any((group) => group.id == preference.groupId)) {
      throw ArgumentError('Invalid Telegram channel preference');
    }
    if ((data.preference(channelId).visibility == ChannelVisibility.vault ||
            preference.visibility == ChannelVisibility.vault) &&
        !channelVaultUnlocked) {
      throw StateError(tr('请先解锁私密区'));
    }
  }

  Future<void> updateChannelPreference(
    int channelId,
    ChannelPreference Function(ChannelPreference) update,
  ) => _changeTelegram((data) {
    final next = update(data.preference(channelId));
    _validateChannelPreference(data, channelId, next);
    return data.copyWith(preferences: {...data.preferences, channelId: next});
  });

  Future<void> updateChannelReadCursor(int channelId, int messageId) {
    if (messageId <= 0) throw ArgumentError.value(messageId, 'messageId');
    return updateChannelPreference(
      channelId,
      (preference) => preference.copyWith(
        lastReadMessageId: max(preference.lastReadMessageId, messageId),
      ),
    );
  }

  Future<void> saveChannelPreferences(Map<int, ChannelPreference> updates) {
    if (updates.isEmpty) return Future.value();
    final preferences = Map<int, ChannelPreference>.of(updates);
    return _changeTelegram((data) {
      for (final entry in preferences.entries) {
        _validateChannelPreference(data, entry.key, entry.value);
      }
      return data.copyWith(preferences: {...data.preferences, ...preferences});
    });
  }

  Future<void> saveChannelGroup(ChannelGroup group) => _changeTelegram(
    (data) => data.copyWith(
      groups: [
        for (final current in data.groups)
          if (current.id != group.id) current,
        group,
      ],
    ),
  );
  Future<void> setChannelGroupVisible(String id, bool visible) =>
      _changeTelegram((data) {
        if (!data.groups.any((group) => group.id == id)) {
          throw ArgumentError.value(id, 'groupId');
        }
        return data.copyWith(
          groups: [
            for (final group in data.groups)
              group.id == id ? group.copyWith(visible: visible) : group,
          ],
        );
      });
  Future<void> removeChannelGroup(String id) => _changeTelegram(
    (data) => data.copyWith(
      groups: [
        for (final group in data.groups)
          if (group.id != id) group,
      ],
      preferences: {
        for (final entry in data.preferences.entries)
          entry.key: entry.value.groupId == id
              ? entry.value.copyWith(groupId: '')
              : entry.value,
      },
    ),
  );

  Future<void> setChannelBookmark(ChannelMessage message, bool saved) =>
      _changeTelegram((data) {
        if (data.preference(message.channelId).visibility ==
                ChannelVisibility.vault &&
            !channelVaultUnlocked) {
          throw StateError(tr('请先解锁私密区'));
        }
        return data.copyWith(
          bookmarks: [
            for (final bookmark in data.bookmarks)
              if (bookmark.message.channelId != message.channelId ||
                  bookmark.message.id != message.id)
                bookmark,
            if (saved)
              ChannelBookmark(
                message: message.sanitizedForStorage(),
                createdAt: DateTime.now().millisecondsSinceEpoch,
              ),
          ],
        );
      });

  Future<void> setChannelVaultPin(String pin) async {
    final epoch = _epoch;
    final vaultEpoch = _telegramVaultEpoch;
    if (pin.isNotEmpty && !RegExp(r'^[0-9]{4,16}$').hasMatch(pin)) {
      throw ArgumentError(tr('解锁码须为 4 至 16 位数字'));
    }
    if ((_telegram.vaultPinHash.isNotEmpty || profile.protected) &&
        !channelVaultUnlocked) {
      throw StateError(tr('请先解锁私密区'));
    }
    final salt = pin.isEmpty ? '' : randomProfileToken();
    final hash = pin.isEmpty ? '' : await _pinHasher(pin, salt);
    if (locked || _epoch != epoch) throw StateError(tr('当前用户已变更，请重试'));
    await _changeTelegram((data) {
      if (vaultEpoch != _telegramVaultEpoch) throw StateError(tr('请先解锁私密区'));
      if (pin.isEmpty &&
          !profile.protected &&
          data.preferences.values.any(
            (preference) => preference.visibility == ChannelVisibility.vault,
          )) {
        throw StateError(tr('私密区仍有频道，请先移出频道或设置用户密码'));
      }
      return data.copyWith(vaultSalt: salt, vaultPinHash: hash);
    });
    if (_epoch == epoch && !locked && vaultEpoch == _telegramVaultEpoch) {
      _telegramVaultUnlocked = pin.isNotEmpty;
      _telegramChanges.emit();
    }
  }

  Future<void> unlockChannelVault(String pin) {
    final epoch = _epoch;
    final vaultEpoch = _telegramVaultEpoch;
    return _queue(() async {
      if (locked) throw StateError(tr('请先解锁当前用户'));
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (vaultEpoch != _telegramVaultEpoch) throw StateError(tr('请先解锁私密区'));
      if (_telegram.vaultPinHash.isEmpty && !profile.protected) {
        throw StateError(tr('请先设置私密区解锁码'));
      }
      final target = _telegram.vaultPinHash.isEmpty
          ? profile
          : LocalProfile(
              id: profile.id,
              name: profile.name,
              admin: profile.admin,
              salt: _telegram.vaultSalt,
              pinHash: _telegram.vaultPinHash,
            );
      await _checkPin(target, pin);
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (vaultEpoch != _telegramVaultEpoch) throw StateError(tr('请先解锁私密区'));
      _telegramVaultUnlocked = true;
      _telegramChanges.emit();
    });
  }

  void lockChannelVault() {
    _telegramVaultEpoch++;
    if (!_telegramVaultUnlocked) return;
    _telegramVaultUnlocked = false;
    _telegramChanges.emit();
  }

  Future<String> exportChannels() async {
    await flushPendingWrites();
    if (locked) throw StateError(tr('请先解锁当前用户'));
    if (_hasVaultData(_telegram) && !channelVaultUnlocked) {
      throw StateError(tr('请先解锁私密区'));
    }
    return jsonEncode(_telegram.toJson(includeVaultLock: false));
  }

  Future<void> importChannels(String content) {
    final incoming = TelegramStore.fromJson(
      Map<String, dynamic>.from(jsonDecode(content) as Map),
    );
    return _changeTelegram((data) {
      if (!channelVaultUnlocked) {
        final ids = {...data.preferences.keys, ...incoming.preferences.keys};
        for (final id in ids) {
          if (data.preference(id).visibility != ChannelVisibility.vault &&
              incoming.preference(id).visibility != ChannelVisibility.vault) {
            continue;
          }
          final before = data.preferences[id];
          final after = incoming.preferences[id];
          final beforeBookmarks = data.bookmarks
              .where((bookmark) => bookmark.message.channelId == id)
              .map((bookmark) => bookmark.toJson())
              .toList();
          final afterBookmarks = incoming.bookmarks
              .where((bookmark) => bookmark.message.channelId == id)
              .map((bookmark) => bookmark.toJson())
              .toList();
          if (jsonEncode(before?.toJson()) != jsonEncode(after?.toJson()) ||
              jsonEncode(beforeBookmarks) != jsonEncode(afterBookmarks)) {
            throw StateError(tr('请先解锁私密区'));
          }
        }
      }
      return incoming.copyWith(
        vaultSalt: data.vaultSalt,
        vaultPinHash: data.vaultPinHash,
      );
    });
  }

  Future<Map<String, Object?>> exportSyncChannels() async {
    await flushPendingWrites();
    if (locked) throw StateError(tr('请先解锁当前用户'));
    return _telegram.toJson(includeVaultLock: false);
  }

  Future<bool> applySyncChannels(
    Map<String, Object?> data, {
    required int epoch,
  }) async {
    if (locked || epoch != _epoch) return false;
    final incoming = TelegramStore.fromJson(Map<String, dynamic>.from(data));
    await _changeTelegram((current) {
      lockChannelVault();
      return incoming.copyWith(
        vaultSalt: current.vaultSalt,
        vaultPinHash: current.vaultPinHash,
      );
    }, notifySync: false);
    return true;
  }
}
