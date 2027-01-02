import 'dart:async';

import 'package:flutter/foundation.dart';

import 'content_translation.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'telegram_image_cache.dart';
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
    this.loaded = false,
    this.error = '',
  });
  final List<ChannelMessage> items;
  final int nextOffsetId;
  final bool hasMore, loading, loaded;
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
       _vaultUnlocked = store.channelVaultUnlocked,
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
  final historyChanges = ValueNotifier(0);
  final _hydratedBookmarks = <String, ChannelMessage>{};
  final _hydrationTokens = <int, Object>{};
  late Set<String> _bookmarkIds = {
    for (final bookmark in store.telegram.bookmarks) bookmark.id,
  };
  final _channels = <int, TelegramChannel>{};
  List<TelegramChannel>? _visible;
  TelegramDialogCursor? _dialogsCursor;
  bool directoryLoaded = false;
  bool get hasMoreChannels => _dialogsCursor != null;
  String directoryError = '';
  String bookmarkError = '';
  TelegramFeedKey? _loadingFeed;
  Object? _feedToken;
  TelegramAuthStatus status = const TelegramAuthStatus();
  String error = '';
  bool loadingChannels = false;
  bool get authorizing => _authToken != null;
  Object? _authToken;
  Object? _statusToken;
  Object? _channelsToken;
  bool _directoryRefreshing = false;
  bool? _resumeDirectoryRefresh;
  bool _vaultUnlocked;
  bool _incognitoAll;
  Future<void>? _mediaClear;
  bool _disposed = false;
  int _epoch;
  int _generation = 0;
  int _bookmarkGeneration = 0;
  Timer? _poll;
  bool _started = false;
  bool _foreground = true;
  static const _feedLimit = 5;
  static const _cachedMessages = 96;

  bool get available => !store.locked && store.canBrowse;
  List<TelegramChannel> get channels => !available
      ? const []
      : List.unmodifiable(
          _channels.values.where((channel) => _canRead(channel.channelId)),
        );
  TelegramChannel? channel(int id) => _canRead(id) ? _channels[id] : null;
  List<ChannelBookmark> get bookmarks => !available
      ? const []
      : List.unmodifiable(
          store.telegram.bookmarks.where(
            (bookmark) => _canRead(bookmark.message.channelId),
          ),
        );
  bool isBookmarked(ChannelMessage message) =>
      _canRead(message.channelId) &&
      _bookmarkIds.contains('${message.channelId}:${message.id}');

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
    if (!foreground && _started && !_disposed) {
      pauseDirectory(remember: true);
      cancelHistory();
      cancelBookmarks();
    }
    if (!_started || !foreground || !available || _disposed) return;
    unawaited(syncStatus());
    if (_resumeDirectoryRefresh case final refresh?) {
      unawaited(_loadDirectory(refresh: refresh));
    }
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
      _vaultUnlocked = store.channelVaultUnlocked;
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
    _resumeDirectoryRefresh = null;
    loadingChannels = false;
    _loadingFeed = null;
    _feedToken = null;
    _feeds.clear();
    _hydratedBookmarks.clear();
    _bookmarkIds = {
      for (final bookmark in store.telegram.bookmarks) bookmark.id,
    };
    bookmarkError = '';
    _hydrationTokens.clear();
    translation.clearCache();
    if (_started) _cancelReads();
  }

  void _clearAccountData() {
    _clearRuntimeData();
    TelegramImageCache.clear();
    _channels.clear();
    _dialogsCursor = null;
    directoryLoaded = false;
    directoryError = '';
    _visible = null;
    _recount();
  }

  void _revokeMedia({bool privateOnly = false}) {
    TelegramImageCache.clear();
    final channelIds = privateOnly
        ? [
            for (final entry in store.telegram.preferences.entries)
              if (entry.value.visibility == ChannelVisibility.vault) entry.key,
          ]
        : const <int>[];
    late final Future<void> task;
    task = (_mediaClear ?? Future<void>.value())
        .then(
          (_) => repository.tgClearMedia(
            privateOnly: privateOnly,
            channelIds: channelIds,
          ),
        )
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
    final unlocked = store.channelVaultUnlocked;
    final lockedVault = _vaultUnlocked && !unlocked;
    _vaultUnlocked = unlocked;
    if (lockedVault) {
      cancelBookmarks();
      translation.clearCache();
      _revokeMedia(privateOnly: true);
    }
    _feeds.removeWhere((key, _) => !_canRead(key.channelId));
    if (_loadingFeed case final key? when !_canRead(key.channelId)) {
      cancelHistory();
    }
    _visible = null;
    final saved = _bookmarkIds = store.telegram.bookmarks
        .map((bookmark) => bookmark.id)
        .toSet();
    _hydratedBookmarks.removeWhere(
      (id, message) => !_canRead(message.channelId) || !saved.contains(id),
    );
    _recount();
    _announce();
  }

  void _cancelReads({TelegramReadScope? scope}) {
    unawaited(
      repository.cancelTelegramReads(scope: scope).catchError((Object failure) {
        DiaryService.add('[Telegram] 取消读取失败：$failure');
      }),
    );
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
    final cached = _visible;
    if (visibility == ChannelVisibility.visible &&
        groupId == null &&
        cached != null) {
      return cached;
    }
    final result = _channels.values.where((channel) {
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
      if (order != 0) return order;
      final activity = right.lastMessageDate.compareTo(left.lastMessageDate);
      return activity != 0
          ? activity
          : left.channelId.compareTo(right.channelId);
    });
    final sorted = List<TelegramChannel>.unmodifiable(result);
    if (visibility == ChannelVisibility.visible && groupId == null) {
      _visible = sorted;
    }
    return sorted;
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
      _acceptStatus(incoming);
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

  void _acceptStatus(TelegramAuthStatus incoming) {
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
      _acceptStatus(incoming);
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

  Future<void> refreshChannels() => _loadDirectory(refresh: true);

  Future<void> loadMoreChannels() => _loadDirectory();

  Future<void> _loadDirectory({bool refresh = false}) async {
    if (!available ||
        loadingChannels ||
        _disposed ||
        !refresh && directoryLoaded && !hasMoreChannels) {
      return;
    }
    final generation = _generation;
    final token = Object();
    final cursor = refresh ? null : _dialogsCursor;
    _directoryRefreshing = refresh;
    _resumeDirectoryRefresh = null;
    _channelsToken = token;
    loadingChannels = true;
    directoryError = '';
    _announce();
    try {
      final page = await repository.tgDialogs(cursor: cursor);
      if (!_current(generation) || _channelsToken != token) return;
      if (page.hasMore &&
          (page.nextCursor == null || page.nextCursor == cursor)) {
        throw StateError('Telegram directory pagination did not advance');
      }
      if (refresh) _channels.clear();
      for (final channel in page.items) {
        _channels[channel.channelId] = channel;
      }
      _dialogsCursor = page.hasMore ? page.nextCursor : null;
      directoryLoaded = true;
      _visible = null;
      _recount();
    } catch (failure) {
      if (_current(generation) && _channelsToken == token) {
        directoryError = failure.toString();
      }
    } finally {
      if (_channelsToken == token) {
        loadingChannels = false;
        _channelsToken = null;
        _announce();
      }
    }
  }

  void pauseDirectory({bool remember = false}) {
    if (!remember) _resumeDirectoryRefresh = null;
    if (!loadingChannels) return;
    if (remember) _resumeDirectoryRefresh = _directoryRefreshing;
    loadingChannels = false;
    _channelsToken = null;
    _cancelReads(scope: TelegramReadScope.directory);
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
    if (_current(generation)) {
      _channels[result.channelId] = result.channel!;
      _visible = null;
      _recount();
      _announce();
    }
    return result;
  }

  Future<void> leave(TelegramChannel channel) async {
    final generation = _generation;
    await repository.tgLeaveChannel(
      channel.channelId,
      accessHash: channel.accessHash,
    );
    if (!_current(generation)) return;
    _channels.remove(channel.channelId);
    _visible = null;
    _feeds.removeWhere((key, _) => key.channelId == channel.channelId);
    if (_loadingFeed?.channelId == channel.channelId) cancelHistory();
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

  void cancelHistory() {
    final key = _loadingFeed;
    if (key == null) return;
    _feedToken = null;
    _loadingFeed = null;
    final previous = _feeds[key];
    if (previous != null) {
      _feeds[key] = TelegramFeed(
        items: previous.items,
        nextOffsetId: previous.nextOffsetId,
        hasMore: previous.hasMore,
        loaded: previous.loaded,
      );
    }
    _cancelReads(scope: TelegramReadScope.history);
    historyChanges.value++;
  }

  Future<void> loadMessages(TelegramFeedKey key, {bool refresh = false}) async {
    if (!_canRead(key.channelId)) {
      throw StateError('Telegram channel is locked');
    }
    final channel = _channels[key.channelId];
    if (channel == null || _disposed) return;
    final previous = _feeds[key] ?? const TelegramFeed();
    if (_loadingFeed == key || !refresh && !previous.hasMore) return;
    cancelHistory();
    final generation = _generation;
    final token = Object();
    _loadingFeed = key;
    _feedToken = token;
    _feeds.remove(key);
    _feeds[key] = TelegramFeed(
      items: previous.items,
      nextOffsetId: previous.nextOffsetId,
      hasMore: previous.hasMore,
      loading: true,
      loaded: previous.loaded,
    );
    while (_feeds.length > _feedLimit) {
      _feeds.remove(_feeds.keys.first);
    }
    historyChanges.value++;
    try {
      if (_mediaClear != null) await _mediaClear;
      if (!_current(generation) || _feedToken != token) return;
      final result = await repository.tgMessages(
        key.channelId,
        accessHash: channel.accessHash,
        offsetId: refresh ? 0 : previous.nextOffsetId,
        limit: 20,
        query: key.query,
        mediaFilter: key.filter,
        hashtag: key.hashtag,
        private: isPrivateChannel(key.channelId),
      );
      if (!_current(generation) ||
          _feedToken != token ||
          !_canRead(key.channelId)) {
        return;
      }
      if (result.hasMore &&
          (result.nextOffsetId <= 0 ||
              !refresh &&
                  previous.nextOffsetId > 0 &&
                  result.nextOffsetId >= previous.nextOffsetId)) {
        throw StateError('Telegram pagination did not advance');
      }
      final merged = <int, ChannelMessage>{
        if (!refresh)
          for (final message in previous.items) message.id: message,
        for (final message in result.items)
          if (message.channelId == key.channelId) message.id: message,
      };
      final items = merged.values.toList()
        ..sort((a, b) => b.id.compareTo(a.id));
      _feeds[key] = TelegramFeed(
        items: List.unmodifiable(items),
        nextOffsetId: result.nextOffsetId,
        hasMore: result.hasMore,
        loaded: true,
      );
    } catch (failure) {
      if (_current(generation) && _feedToken == token) {
        _feeds[key] = TelegramFeed(
          items: previous.items,
          nextOffsetId: previous.nextOffsetId,
          hasMore: previous.hasMore,
          loaded: previous.loaded,
          error: failure.toString(),
        );
      }
    } finally {
      if (_feedToken == token) {
        _loadingFeed = null;
        _feedToken = null;
        historyChanges.value++;
      }
    }
  }

  bool isPrivateChannel(int id) =>
      store.telegram.preference(id).visibility == ChannelVisibility.vault;

  void retainHistory(int channelId) {
    if (_loadingFeed?.channelId == channelId) cancelHistory();
    for (final entry in _feeds.entries.toList()) {
      if (entry.key.channelId != channelId ||
          entry.value.items.length <= _cachedMessages) {
        continue;
      }
      _feeds.remove(entry.key);
    }
  }

  void cancelBookmarks() {
    _bookmarkGeneration++;
    _hydrationTokens.clear();
    _cancelReads(scope: TelegramReadScope.bookmarks);
  }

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

  String? translated(ChannelMessage message) =>
      _canRead(message.channelId) ? translation.cached(message.text) : null;

  Future<String?> translate(ChannelMessage message) async {
    if (!_canRead(message.channelId)) return null;
    final generation = _generation;
    if (!await translation.activate(text: message.text) ||
        !_current(generation) ||
        !_canRead(message.channelId)) {
      return null;
    }
    final result = await translation.translate(message.text);
    return _current(generation) && _canRead(message.channelId) ? result : null;
  }

  ChannelMessage? hydratedBookmark(ChannelBookmark bookmark) =>
      _canRead(bookmark.message.channelId)
      ? _hydratedBookmarks[bookmark.id]
      : null;

  Future<void> hydrateBookmarks({
    required Iterable<ChannelBookmark> items,
  }) async {
    bookmarkError = '';
    final generation = _generation;
    final bookmarkGeneration = _bookmarkGeneration;
    if (_mediaClear != null) await _mediaClear;
    if (!_current(generation) || bookmarkGeneration != _bookmarkGeneration) {
      return;
    }
    final byChannel = <int, List<ChannelBookmark>>{};
    for (final bookmark in items) {
      if (!_canRead(bookmark.message.channelId) ||
          _hydratedBookmarks.containsKey(bookmark.id)) {
        continue;
      }
      (byChannel[bookmark.message.channelId] ??= []).add(bookmark);
    }
    final pending = byChannel.entries.iterator;
    Future<void> hydrateNext() async {
      while (pending.moveNext()) {
        final entry = pending.current;
        if (!_current(generation) ||
            bookmarkGeneration != _bookmarkGeneration) {
          return;
        }
        if (_hydrationTokens.containsKey(entry.key)) continue;
        final channel = _channels[entry.key];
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
              throw StateError(
                'Telegram bookmark contains too many message IDs',
              );
            }
            batch.addAll(ids);
            included.addAll(ids);
          }
          if (batch.isNotEmpty) batches.add(batch.toList()..sort());
          for (final ids in batches) {
            if (_hydrationTokens[entry.key] != token) return;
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
                _bookmarkIds.contains(bookmark.id)) {
              _hydratedBookmarks[bookmark.id] = message;
            }
          }
        } catch (failure) {
          if (_current(generation) && _hydrationTokens[entry.key] == token) {
            bookmarkError = failure.toString();
          }
        } finally {
          if (_hydrationTokens[entry.key] == token) {
            _hydrationTokens.remove(entry.key);
          }
          if (_current(generation)) historyChanges.value++;
        }
      }
    }

    await Future.wait([hydrateNext(), hydrateNext()]);
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    store.sessionListenable.removeListener(_sessionChanged);
    store.telegramListenable.removeListener(_preferencesChanged);
    translation.revision.removeListener(_announce);
    if (_started) _cancelReads();
    unreadCount.dispose();
    historyChanges.dispose();
    super.dispose();
  }
}
