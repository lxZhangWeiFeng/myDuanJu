import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'content_translation.dart';
import 'core_bridge.dart';
import 'local_store.dart';
import 'telegram_models.dart';

typedef TelegramFeedKey = ({
  int channelId,
  String query,
  TelegramMediaFilter filter,
  String hashtag,
});

class TelegramFeed {
  const TelegramFeed({
    this.items = const [],
    this.nextOffsetId = 0,
    this.hasMore = true,
    this.loading = false,
    this.error = '',
  });
  final List<ChannelMessage> items;
  final int nextOffsetId;
  final bool hasMore, loading;
  final String error;
}

class TelegramController extends ChangeNotifier {
  TelegramController(
    this.repository,
    this.store, {
    ContentTranslation? translation,
    this.pollInterval = const Duration(seconds: 2),
  }) : translation = translation ?? channelContentTranslation,
       _epoch = store.profileEpoch,
       _vaultEpoch = store.telegramVaultEpoch,
       _incognitoAll = store.incognitoBrowse == 'all' {
    store.sessionListenable.addListener(_sessionChanged);
    store.telegramListenable.addListener(_preferencesChanged);
    this.translation.revision.addListener(_announce);
  }

  final AppRepository repository;
  final LocalStore store;
  final ContentTranslation translation;
  final Duration pollInterval;
  final unreadCount = ValueNotifier(0);
  final _feeds = <TelegramFeedKey, TelegramFeed>{};
  final _feedTokens = <TelegramFeedKey, Object>{};
  final _translations = <String, String>{};
  final _hydratedBookmarks = <String, ChannelMessage>{};
  final _hydrationTokens = <int, Object>{};
  final _aggregateCursors =
      <
        ({
          String query,
          TelegramMediaFilter filter,
          String hashtag,
          String? groupId,
        }),
        int
      >{};
  final _aggregateTokens =
      <
        ({
          String query,
          TelegramMediaFilter filter,
          String hashtag,
          String? groupId,
        }),
        Object
      >{};
  List<TelegramChannel> _channels = const [];
  TelegramAuthStatus status = const TelegramAuthStatus();
  String error = '';
  bool loadingChannels = false;
  bool get authorizing => _authToken != null;
  Object? _authToken;
  Object? _statusToken;
  Object? _channelsToken;
  int _vaultEpoch;
  bool _incognitoAll;
  Future<void>? _mediaClear;
  bool _disposed = false;
  int _epoch;
  int _generation = 0;
  Timer? _poll;
  bool _started = false;
  bool _foreground = true;
  int _feedLimit = 24;

  bool get available => !store.locked && store.canBrowse;
  List<TelegramChannel> get channels => !available
      ? const []
      : List.unmodifiable(
          _channels.where((channel) => _canRead(channel.channelId)),
        );
  List<ChannelBookmark> get bookmarks => !available
      ? const []
      : List.unmodifiable(
          store.telegram.bookmarks.where(
            (bookmark) => _canRead(bookmark.message.channelId),
          ),
        );

  bool _current(int generation) =>
      !_disposed &&
      available &&
      generation == _generation &&
      _epoch == store.profileEpoch;

  void _announce() {
    if (!_disposed) notifyListeners();
  }

  void start() {
    if (_started) return;
    _started = true;
    setForeground(true);
  }

  void setForeground(bool foreground) {
    _foreground = foreground;
    _poll?.cancel();
    _poll = null;
    if (!_started || !foreground || !available || _disposed) return;
    unawaited(syncStatus());
    _updatePolling();
  }

  void _updatePolling() {
    final waiting =
        status.state == TelegramAuthState.connecting ||
        status.state == TelegramAuthState.qrWaiting;
    if (!_started || !_foreground || !available || _disposed || !waiting) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    _poll ??= Timer.periodic(pollInterval, (_) => unawaited(syncStatus()));
  }

  void _sessionChanged() {
    final incognitoAll = store.incognitoBrowse == 'all';
    final changedProfile = _epoch != store.profileEpoch;
    final changedIncognito = _incognitoAll != incognitoAll;
    _incognitoAll = incognitoAll;
    if (changedProfile || !available) {
      _epoch = store.profileEpoch;
      _authToken = null;
      _statusToken = null;
      _clearAccountData();
      status = const TelegramAuthStatus();
      error = '';
      _revokeMedia();
    } else if (changedIncognito) {
      _clearRuntimeData();
      _revokeMedia();
    }
    _announce();
    setForeground(_foreground);
  }

  void _clearRuntimeData() {
    _generation++;
    _channelsToken = null;
    loadingChannels = false;
    _feeds.clear();
    _feedTokens.clear();
    _translations.clear();
    _hydratedBookmarks.clear();
    _hydrationTokens.clear();
    _aggregateCursors.clear();
    _aggregateTokens.clear();
    translation.clearCache();
  }

  void _clearAccountData() {
    _clearRuntimeData();
    _channels = const [];
    loadingChannels = false;
    _recount();
  }

  void _revokeMedia() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    late final Future<void> task;
    task = (_mediaClear ?? Future<void>.value())
        .then((_) => repository.tgClearMedia())
        .catchError((Object failure) {
          if (_disposed) return;
          error = failure.toString();
          _announce();
        })
        .whenComplete(() {
          if (identical(_mediaClear, task)) _mediaClear = null;
        });
    _mediaClear = task;
  }

  void _preferencesChanged() {
    if (_vaultEpoch != store.telegramVaultEpoch) {
      _vaultEpoch = store.telegramVaultEpoch;
      _clearRuntimeData();
      _revokeMedia();
    }
    _feeds.removeWhere((key, _) => !_canRead(key.channelId));
    _feedTokens.removeWhere((key, _) => !_canRead(key.channelId));
    final saved = store.telegram.bookmarks
        .map((bookmark) => bookmark.id)
        .toSet();
    _hydratedBookmarks.removeWhere(
      (id, message) => !_canRead(message.channelId) || !saved.contains(id),
    );
    _recount();
    _announce();
  }

  List<TelegramChannel> channelsFor({
    ChannelVisibility visibility = ChannelVisibility.visible,
    String? groupId,
  }) {
    if (!available ||
        visibility == ChannelVisibility.vault && !store.channelVaultUnlocked) {
      return const [];
    }
    final data = store.telegram;
    final result = _channels.where((channel) {
      final preference = data.preference(channel.channelId);
      return !store.isChannelRestricted(channel.channelId) &&
          preference.visibility == visibility &&
          (groupId == null || preference.groupId == groupId) &&
          (visibility != ChannelVisibility.visible ||
              data.groupVisible(preference.groupId));
    }).toList();
    result.sort((left, right) {
      final a = data.preference(left.channelId),
          b = data.preference(right.channelId);
      final pinned = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
      if (pinned != 0) return pinned;
      final order = a.order.compareTo(b.order);
      return order != 0 ? order : left.channelId.compareTo(right.channelId);
    });
    return List.unmodifiable(result);
  }

  void _recount() {
    unreadCount.value = channelsFor().fold(0, (total, channel) {
      final preference = store.telegram.preference(channel.channelId);
      if (preference.muted ||
          preference.lastReadMessageId >= channel.topMessageId) {
        return total;
      }
      return total + channel.unreadCount;
    });
  }

  Future<void> syncStatus() async {
    if (!available || _statusToken != null || authorizing || _disposed) return;
    final token = Object();
    _statusToken = token;
    try {
      var incoming = await repository.tgStatus();
      if (!_requestCurrent(token)) return;
      if (!incoming.configured &&
          store.profile.admin &&
          NativeRepository.telegramApiId.isNotEmpty &&
          NativeRepository.telegramApiHash.isNotEmpty) {
        final apiId = int.tryParse(NativeRepository.telegramApiId);
        if (apiId == null ||
            apiId <= 0 ||
            !RegExp(
              r'^[a-fA-F0-9]{32}$',
            ).hasMatch(NativeRepository.telegramApiHash)) {
          throw StateError('Invalid Telegram build credentials');
        }
        incoming = await repository.tgSaveCredentials(
          apiId: apiId,
          apiHash: NativeRepository.telegramApiHash,
        );
        if (!_requestCurrent(token)) return;
      }
      await _acceptStatus(incoming);
    } catch (failure) {
      if (_requestCurrent(token)) {
        error = failure.toString();
        _announce();
      }
    } finally {
      if (identical(_statusToken, token)) _statusToken = null;
    }
  }

  bool _requestCurrent(Object token, {bool authorization = false}) =>
      !_disposed &&
      available &&
      _epoch == store.profileEpoch &&
      identical(token, authorization ? _authToken : _statusToken);

  Future<void> _acceptStatus(TelegramAuthStatus incoming) async {
    final wasAuthorized = status.state == TelegramAuthState.authorized;
    final changedUser = status.user?.id != incoming.user?.id;
    status = incoming;
    error = incoming.error;
    if (changedUser ||
        wasAuthorized && incoming.state != TelegramAuthState.authorized ||
        incoming.state == TelegramAuthState.loggedOut ||
        incoming.state == TelegramAuthState.unconfigured) {
      _clearAccountData();
    }
    _updatePolling();
    _announce();
    if (incoming.state == TelegramAuthState.authorized &&
        (!wasAuthorized || changedUser)) {
      await refreshChannels();
    }
  }

  Future<void> _authorize(Future<TelegramAuthStatus> Function() action) {
    if (authorizing) throw StateError('Telegram authorization is in progress');
    return _performAuthorization(action);
  }

  Future<void> _performAuthorization(
    Future<TelegramAuthStatus> Function() action,
  ) async {
    if (!available || _disposed) throw StateError('Telegram access is locked');
    final token = Object();
    _authToken = token;
    _statusToken = null;
    error = '';
    _announce();
    try {
      final incoming = await action();
      if (!_requestCurrent(token, authorization: true)) return;
      await _acceptStatus(incoming);
    } catch (failure) {
      if (_requestCurrent(token, authorization: true)) {
        error = failure.toString();
        rethrow;
      }
    } finally {
      if (identical(_authToken, token)) {
        _authToken = null;
        _announce();
        _updatePolling();
      }
    }
  }

  Future<void> saveCredentials({
    required int apiId,
    required String apiHash,
    bool clear = false,
  }) => _authorize(
    () => repository.tgSaveCredentials(
      apiId: apiId,
      apiHash: apiHash,
      clear: clear,
    ),
  );
  Future<void> startQr() => _authorize(repository.tgAuthStartQr);
  Future<void> sendCode(String phone) =>
      _authorize(() => repository.tgAuthSendCode(phone));
  Future<void> verifyCode(String code) =>
      _authorize(() => repository.tgAuthVerifyCode(code));
  Future<void> verifyPassword(String password) =>
      _authorize(() => repository.tgAuthVerifyPassword(password));
  Future<void> cancelAuth() => _performAuthorization(repository.tgAuthCancel);
  Future<void> logout() => _authorize(() async {
    try {
      return await repository.tgAuthLogout();
    } catch (_) {
      final incoming = await repository.tgStatus();
      if (incoming.state == TelegramAuthState.loggedOut ||
          incoming.state == TelegramAuthState.unconfigured) {
        return incoming;
      }
      rethrow;
    }
  });
  Future<TelegramConnectionResult> testConnection() =>
      repository.tgTestConnection();
  Future<TelegramResolvedChannel> resolve(
    String target, {
    bool private = false,
  }) => repository.tgResolveChannel(target, private: private);

  Future<void> refreshChannels() async {
    if (!available || loadingChannels || _disposed) return;
    final generation = _generation;
    final token = Object();
    _channelsToken = token;
    loadingChannels = true;
    error = '';
    _announce();
    try {
      if (_mediaClear != null) await _mediaClear;
      if (!_current(generation)) return;
      final result = await repository.tgDialogs(private: true);
      if (!_current(generation)) return;
      _channels = List.unmodifiable(result.items);
      _recount();
    } catch (failure) {
      if (_current(generation)) error = failure.toString();
    } finally {
      if (identical(_channelsToken, token)) {
        loadingChannels = false;
        _channelsToken = null;
        _announce();
      }
    }
  }

  Future<TelegramJoinResult> join(
    String target, {
    ChannelVisibility visibility = ChannelVisibility.visible,
    String groupId = '',
    bool refresh = true,
  }) async {
    final generation = _generation;
    final result = await repository.tgJoinChannel(target);
    if (!_current(generation) || !result.joined) return result;
    if (result.channelId <= 0) {
      throw StateError('Telegram join returned no channel ID');
    }
    await store.updateChannelPreference(
      result.channelId,
      (preference) =>
          preference.copyWith(visibility: visibility, groupId: groupId),
    );
    if (refresh && _current(generation)) await refreshChannels();
    return result;
  }

  Future<void> leave(TelegramChannel channel) async {
    final generation = _generation;
    await repository.tgLeaveChannel(
      channel.channelId,
      accessHash: channel.accessHash,
    );
    if (!_current(generation)) return;
    _channels = List.unmodifiable(
      _channels.where((item) => item.channelId != channel.channelId),
    );
    _feeds.removeWhere((key, _) => key.channelId == channel.channelId);
    _feedTokens.removeWhere((key, _) => key.channelId == channel.channelId);
    _recount();
    _announce();
  }

  TelegramFeed feed(TelegramFeedKey key) {
    if (!_canRead(key.channelId)) return const TelegramFeed(hasMore: false);
    return _feeds[key] ?? const TelegramFeed();
  }

  bool _canRead(int id) =>
      available &&
      !store.isChannelRestricted(id) &&
      (store.telegram.preference(id).visibility != ChannelVisibility.vault ||
          store.channelVaultUnlocked);

  Future<void> loadMessages(TelegramFeedKey key, {bool refresh = false}) async {
    if (!_canRead(key.channelId)) {
      throw StateError('Telegram channel is locked');
    }
    final previous = _feeds[key] ?? const TelegramFeed();
    if (previous.loading || !refresh && !previous.hasMore) return;
    final channel = _channels.firstWhere(
      (channel) => channel.channelId == key.channelId,
    );
    final generation = _generation;
    final token = Object();
    _feedTokens[key] = token;
    _feeds.remove(key);
    _feeds[key] = TelegramFeed(
      items: previous.items,
      nextOffsetId: previous.nextOffsetId,
      hasMore: previous.hasMore,
      loading: true,
    );
    while (_feeds.length > _feedLimit) {
      final oldest = _feeds.keys.first;
      _feeds.remove(oldest);
      _feedTokens.remove(oldest);
    }
    _announce();
    try {
      if (_mediaClear != null) await _mediaClear;
      if (!_current(generation) || _feedTokens[key] != token) return;
      final result = await repository.tgMessages(
        key.channelId,
        accessHash: channel.accessHash,
        offsetId: refresh ? 0 : previous.nextOffsetId,
        query: key.query,
        mediaFilter: key.filter,
        hashtag: key.hashtag,
        private:
            store.telegram.preference(key.channelId).visibility ==
            ChannelVisibility.vault,
      );
      if (!_current(generation) ||
          _feedTokens[key] != token ||
          !_canRead(key.channelId)) {
        return;
      }
      if (result.hasMore && result.nextOffsetId <= 0 ||
          !refresh &&
              result.hasMore &&
              result.nextOffsetId == previous.nextOffsetId) {
        throw StateError('Telegram pagination did not advance');
      }
      final merged = <int, ChannelMessage>{
        if (!refresh)
          for (final message in previous.items) message.id: message,
        for (final message in result.items) message.id: message,
      };
      final items = merged.values.toList()..sort(_compareMessages);
      _feeds[key] = TelegramFeed(
        items: List.unmodifiable(items),
        nextOffsetId: result.nextOffsetId,
        hasMore: result.hasMore,
      );
      if (store.telegram.preference(key.channelId).autoTranslate) {
        for (final message in result.items) {
          unawaited(translate(message));
        }
      }
    } catch (failure) {
      if (_current(generation) && _feedTokens[key] == token) {
        _feeds[key] = TelegramFeed(
          items: previous.items,
          nextOffsetId: previous.nextOffsetId,
          hasMore: previous.hasMore,
          error: failure.toString(),
        );
      }
    } finally {
      if (_current(generation)) _announce();
    }
  }

  static int _compareMessages(ChannelMessage left, ChannelMessage right) {
    final date = right.date.compareTo(left.date);
    if (date != 0) return date;
    final id = right.id.compareTo(left.id);
    return id != 0 ? id : left.channelId.compareTo(right.channelId);
  }

  List<ChannelMessage> aggregate({
    String query = '',
    TelegramMediaFilter filter = TelegramMediaFilter.all,
    String hashtag = '',
    String? groupId,
  }) {
    final messages = <String, ChannelMessage>{};
    for (final channel in channelsFor(groupId: groupId)) {
      if (!store.telegram.preference(channel.channelId).includeInAll) continue;
      final key = (
        channelId: channel.channelId,
        query: query,
        filter: filter,
        hashtag: hashtag,
      );
      for (final message in feed(key).items) {
        messages['${message.channelId}:${message.id}'] = message;
      }
    }
    return List.unmodifiable(messages.values.toList()..sort(_compareMessages));
  }

  Future<void> loadAggregate({
    bool refresh = false,
    String query = '',
    TelegramMediaFilter filter = TelegramMediaFilter.all,
    String hashtag = '',
    String? groupId,
  }) async {
    final generation = _generation;
    final selected = channelsFor(groupId: groupId)
        .where(
          (channel) =>
              store.telegram.preference(channel.channelId).includeInAll,
        )
        .toList();
    _feedLimit = max(24, min(64, selected.length + 8));
    final key = (
      query: query,
      filter: filter,
      hashtag: hashtag,
      groupId: groupId,
    );
    if (_aggregateTokens.containsKey(key)) return;
    final token = Object();
    _aggregateTokens[key] = token;
    var cursor = refresh ? 0 : _aggregateCursors[key] ?? 0;
    if (cursor >= selected.length) cursor = 0;
    final batch = selected.skip(cursor).take(24).toList();
    try {
      for (var index = 0; index < batch.length; index += 3) {
        if (!_current(generation) || _aggregateTokens[key] != token) return;
        await Future.wait([
          for (final channel in batch.skip(index).take(3))
            loadMessages((
              channelId: channel.channelId,
              query: query,
              filter: filter,
              hashtag: hashtag,
            ), refresh: refresh),
        ]);
      }
      if (_current(generation) && _aggregateTokens[key] == token) {
        _aggregateCursors[key] = cursor + batch.length;
      }
    } finally {
      if (_aggregateTokens[key] == token) _aggregateTokens.remove(key);
    }
  }

  String aggregateError({
    String query = '',
    TelegramMediaFilter filter = TelegramMediaFilter.all,
    String hashtag = '',
    String? groupId,
  }) => channelsFor(groupId: groupId)
      .where(
        (channel) => store.telegram.preference(channel.channelId).includeInAll,
      )
      .map(
        (channel) => feed((
          channelId: channel.channelId,
          query: query,
          filter: filter,
          hashtag: hashtag,
        )).error,
      )
      .where((error) => error.isNotEmpty)
      .toSet()
      .join(String.fromCharCode(10));

  Future<void> markRead(
    TelegramChannel channel,
    int messageId, {
    bool remote = true,
  }) async {
    if (!_canRead(channel.channelId)) {
      throw StateError('Telegram channel is locked');
    }
    if (store.isIncognito('telegram')) return;
    final generation = _generation;
    await store.updateChannelReadCursor(channel.channelId, messageId);
    final next = store.telegram.preference(channel.channelId).lastReadMessageId;
    if (remote && store.profile.admin && _current(generation)) {
      await repository.tgMarkRead(
        channel.channelId,
        next,
        accessHash: channel.accessHash,
      );
    }
  }

  String? translated(ChannelMessage message) => _canRead(message.channelId)
      ? _translations['${message.channelId}:${message.id}'] ??
            translation.cached(message.text)
      : null;
  Future<String?> translate(ChannelMessage message) async {
    if (!_canRead(message.channelId)) return null;
    final generation = _generation;
    if (!await translation.activate(text: message.text)) {
      return null;
    }
    final result = await translation.translate(message.text);
    if (!_current(generation) || !_canRead(message.channelId)) return null;
    if (result != null) {
      _translations['${message.channelId}:${message.id}'] = result;
      _announce();
    }
    return result;
  }

  ChannelMessage? hydratedBookmark(ChannelBookmark bookmark) =>
      _canRead(bookmark.message.channelId)
      ? _hydratedBookmarks[bookmark.id]
      : null;

  Future<void> hydrateBookmarks({
    Iterable<ChannelBookmark> items = const [],
  }) async {
    final generation = _generation;
    if (_mediaClear != null) await _mediaClear;
    if (!_current(generation)) return;
    final requested = items.isEmpty ? bookmarks : items.toList();
    final byChannel = <int, List<ChannelBookmark>>{};
    for (final bookmark in requested) {
      if (!_canRead(bookmark.message.channelId) ||
          _hydratedBookmarks.containsKey(bookmark.id)) {
        continue;
      }
      (byChannel[bookmark.message.channelId] ??= []).add(bookmark);
    }
    for (final entry in byChannel.entries) {
      if (!_current(generation)) return;
      if (_hydrationTokens.containsKey(entry.key)) continue;
      final channel = _channels
          .where((channel) => channel.channelId == entry.key)
          .firstOrNull;
      if (channel == null) continue;
      final token = Object();
      _hydrationTokens[entry.key] = token;
      final refreshed = <int, ChannelMessage>{};
      try {
        final batches = <List<int>>[];
        var batch = <int>{};
        final included = <int>{};
        for (final bookmark in entry.value) {
          final ids = {bookmark.message.id, ...bookmark.message.messageIds};
          if (included.containsAll(ids)) continue;
          if (batch.union(ids).length > 100 && batch.isNotEmpty) {
            batches.add(batch.toList()..sort());
            batch = {};
          }
          if (ids.length > 100) {
            throw StateError('Telegram bookmark contains too many message IDs');
          }
          batch.addAll(ids);
          included.addAll(ids);
        }
        if (batch.isNotEmpty) batches.add(batch.toList()..sort());
        for (final ids in batches) {
          final result = await repository.tgMessagesByIds(
            entry.key,
            ids,
            accessHash: channel.accessHash,
            private:
                store.telegram.preference(entry.key).visibility ==
                ChannelVisibility.vault,
          );
          if (!_current(generation) ||
              !_canRead(entry.key) ||
              _hydrationTokens[entry.key] != token) {
            return;
          }
          for (final message in result) {
            refreshed[message.id] = message;
            for (final id in message.messageIds) {
              refreshed[id] = message;
            }
          }
        }
        for (final bookmark in entry.value) {
          final message = refreshed[bookmark.message.id];
          if (message != null &&
              message.channelId == entry.key &&
              bookmarks.any((saved) => saved.id == bookmark.id)) {
            _hydratedBookmarks[bookmark.id] = message;
          }
        }
      } catch (failure) {
        if (_current(generation) && _hydrationTokens[entry.key] == token) {
          error = failure.toString();
        }
      } finally {
        if (_hydrationTokens[entry.key] == token) {
          _hydrationTokens.remove(entry.key);
        }
        if (_current(generation)) _announce();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    store.sessionListenable.removeListener(_sessionChanged);
    store.telegramListenable.removeListener(_preferencesChanged);
    translation.revision.removeListener(_announce);
    unreadCount.dispose();
    super.dispose();
  }
}
