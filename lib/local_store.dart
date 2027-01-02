import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'diary_service.dart';
import 'download_preferences.dart';
import 'follow_state.dart';
import 'local_files.dart';
import 'local_profiles.dart';
import 'local_snapshot.dart';
import 'local_store_persistence.dart';
import 'models.dart';
import 'playback_preferences.dart';
import 'source_modules.dart';
import 'theme_color.dart';
import 'webdav_sync_data.dart';
import 'telegram_models.dart';
import 'telegram_store.dart';

part 'local_store_sync.dart';
part 'local_store_telegram.dart';

enum PhoneListLayout { threeColumns, twoColumns, cards }

const sourceGroupNameLimit = 24;
const _maxSourceSettings = 1000;

String _sourceGroupName(Object? value) {
  final name = value is String ? value.trim() : '';
  return name.characters.length <= sourceGroupNameLimit ? name : '';
}

final _phoneListLayouts = PhoneListLayout.values.asNameMap();
const _usersFile = LocalFiles.marker;
const _settingsFile = 'settings.json';
const _pendingRepositories = 'pendingModuleRepositories';
const _displayModes = {'auto', 'television', 'phone', 'pad', 'window'};
const _themeModes = {'light', 'dark', 'system'};
const _glassEffectModes = {'auto', 'on', 'frosted', 'off'};
const _languages = {'system', 'zh', 'en'};
Map<String, String> get coverBlurLaunchModes => {
  'off': tr('关闭'),
  'adult': tr('仅限制级'),
  'all': tr('全部'),
};
Map<String, String> get incognitoBrowseModes => {
  'off': tr('关闭'),
  'adult': tr('仅限制级'),
  'all': tr('全部'),
};
const _retiredKeys = {
  'checkUpdates',
  'shareUsage',
  'usageAnalytics',
  'ignoredUpdate',
  'ignoredUpdateVersion',
};
const _movedFlags = {
  'followSystemColor': 'followSystemColor',
  'autoExport': 'exportAfterDownload',
  'deleteAfterAutoExport': 'deleteAfterAutoExport',
  'deleteAfterManualExport': 'deleteAfterManualExport',
  'televisionKeyboard': 'televisionKeyboard',
};
const _movedTexts = {'themeColor'};
const _backupFlagDefaults = {
  'followSystemColor': true,
  'televisionKeyboard': false,
  'historyTab': true,
  'exploreBanner': true,
  'pureBlack': false,
  'largeTextMode': false,
  'translateContent': false,
  'blurCoversButton': true,
  'blurAllCovers': true,
  'exportAfterDownload': false,
  'deleteAfterAutoExport': false,
  'deleteAfterManualExport': false,
};
String get _blocked => tr('本地用户配置损坏，已锁定访问。原始记录已保留，请重新读取或从备份恢复。');
String get _unreadable =>
    tr('读写本地记录时系统报错，已锁定访问，原有记录已保留。请稍后重新读取；反复出现时请查看日记里的报错内容。');

String _userFile(String id, String name) => 'users/$id/$name.json';

List<Object?> _list(Object? value) => value is List ? value : const [];
Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Iterable<Map<String, dynamic>> _rows(
  Object? value, {
  void Function()? onInvalid,
}) sync* {
  for (final row in _list(value)) {
    if (row is! Map) {
      onInvalid?.call();
      continue;
    }
    try {
      yield Map<String, dynamic>.from(row);
    } catch (_) {
      onInvalid?.call();
    }
  }
}

Set<String> _limitedSourceIds(Iterable<String> ids) {
  final limited = <String>{};
  for (final id in ids) {
    if (!validSourceId(id)) continue;
    limited.add(id);
    if (limited.length == _maxSourceSettings) break;
  }
  return limited;
}

Map<String, bool> _limitSourceSwitches(Map<String, bool> switches) {
  if (switches.length <= _maxSourceSettings) return switches;
  final knownDisabled = <MapEntry<String, bool>>[];
  final knownEnabled = <MapEntry<String, bool>>[];
  final otherDisabled = <MapEntry<String, bool>>[];
  final otherEnabled = <MapEntry<String, bool>>[];
  for (final entry in switches.entries) {
    if (SourceSite.isKnown(entry.key)) {
      (entry.value ? knownEnabled : knownDisabled).add(entry);
    } else {
      (entry.value ? otherEnabled : otherDisabled).add(entry);
    }
  }
  return Map.fromEntries(
    knownDisabled
        .followedBy(knownEnabled)
        .followedBy(otherDisabled)
        .followedBy(otherEnabled)
        .take(_maxSourceSettings),
  );
}

bool _sameDrama(Drama a, Drama b) =>
    identical(a, b) ||
    a.id == b.id &&
        a.source == b.source &&
        a.sourceId == b.sourceId &&
        a.title == b.title &&
        a.description == b.description &&
        a.cover == b.cover &&
        a.episodes == b.episodes &&
        a.category == b.category &&
        a.vipStatus == b.vipStatus &&
        a.heat == b.heat &&
        a.views == b.views &&
        a.onlineDate == b.onlineDate &&
        a.score == b.score &&
        a.releaseStatus == b.releaseStatus &&
        a.badge == b.badge &&
        a.remark == b.remark &&
        a.kind == b.kind &&
        a.layout == b.layout &&
        a.open == b.open &&
        a.childCategory == b.childCategory &&
        a.childLayout == b.childLayout &&
        listEquals(a.tags, b.tags);

bool _sameSeriesSeasonNotice(SeriesSeasonNotice a, SeriesSeasonNotice b) =>
    identical(a, b) ||
    a.id == b.id &&
        a.title == b.title &&
        a.season == b.season &&
        a.unit == b.unit &&
        a.read == b.read;

bool _sameSeriesSeasons(
  Map<String, SeriesSeasonNotice> a,
  Map<String, SeriesSeasonNotice> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || !_sameSeriesSeasonNotice(entry.value, other)) {
      return false;
    }
  }
  return true;
}

bool _sameFollowState(FollowState a, FollowState b) =>
    identical(a, b) ||
    a.knownEpisodes == b.knownEpisodes &&
        a.readEpisodes == b.readEpisodes &&
        a.seasonsSeeded == b.seasonsSeeded &&
        a.seasonsCataloged == b.seasonsCataloged &&
        _sameSeriesSeasons(a.seriesSeasons, b.seriesSeasons) &&
        sameSeriesCatalog(a.seriesCatalog, b.seriesCatalog);

enum _StoreChannel {
  appearance,
  session,
  history,
  follow,
  search,
  source,
  layout,
  preferences,
}

class _StoreSignal extends ChangeNotifier {
  void emit() => notifyListeners();
}

class _LoadedUser {
  final incomplete = <String>{};
  final corruptFiles = <String>[];
  int invalidRecords = 0;
  final history = <String, WatchEntry>{};
  final favorites = <String, Drama>{};
  final states = <String, FollowState>{};
  final checks = <String, FollowCheck>{};
  late final Map<String, Object?> settings;
  late final SyncMeta meta;
  TelegramStore telegram = const TelegramStore();
}

class _FavoriteChanges {
  final dramas = <String, Drama>{};
  final states = <String, FollowState>{};
  final deleted = <String>{};

  bool get isEmpty => dramas.isEmpty && states.isEmpty && deleted.isEmpty;

  void follow(Drama drama, Map<String, FollowState> current) {
    dramas[drama.id] = drama;
    if (!current.containsKey(drama.id)) {
      states[drama.id] = FollowState.initial(drama);
    }
    for (final entry in current.entries) {
      if (entry.key == drama.id) continue;
      final next = entry.value.removeSeriesSeason(drama.id);
      if (!identical(next, entry.value)) states[entry.key] = next;
    }
  }

  void applyTo(
    Map<String, Drama> entries,
    Map<String, FollowState> followStates,
  ) {
    for (final id in deleted) {
      entries.remove(id);
      followStates.remove(id);
    }
    entries.addAll(dramas);
    followStates.addAll(states);
  }
}

List<WatchEntry> _orderedHistory(Iterable<WatchEntry> entries) {
  final rows = entries.indexed.toList()
    ..sort((a, b) {
      final order = b.$2.updatedAt.compareTo(a.$2.updatedAt);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
  return [for (final row in rows) row.$2];
}

class LocalStore extends ChangeNotifier {
  LocalStore._(
    this.preferences,
    this._persistence,
    this._pinHasher,
    this._moduleBackup,
  );

  static Future<LocalStore> open(
    SharedPreferences preferences,
    LocalStorePersistence persistence, {
    Future<String> Function(String, String)? pinHasher,
    ModuleRepositoryBackup? moduleBackup,
  }) async {
    final store = LocalStore._(
      preferences,
      persistence,
      pinHasher ?? hashProfilePin,
      moduleBackup,
    );
    await store._initialize();
    return store;
  }

  final SharedPreferences preferences;
  final LocalStorePersistence _persistence;
  final ModuleRepositoryBackup? _moduleBackup;
  LocalFiles get files => switch (_persistence) {
    final LocalFiles files => files,
    _ => throw StateError(tr('当前持久化实现不支持 LocalFiles 访问')),
  };
  LocalStorePersistence get persistence => _persistence;
  final Future<String> Function(String pin, String salt) _pinHasher;
  Map<String, WatchEntry> _history = {};
  ({int sourceRevision, int epoch, List<WatchEntry> entries})? _historyCache;
  Map<String, Drama> _favorites = {};
  ({int sourceRevision, int epoch, List<Drama> entries})? _favoritesCache;
  Map<String, FollowState> _followStates = {};
  Map<String, FollowCheck> _followChecks = {};
  SyncMeta _syncMeta = const SyncMeta();
  TelegramStore _telegram = const TelegramStore();
  bool _telegramVaultUnlocked = false;
  int _telegramVaultEpoch = 0;
  Set<int> _adminVaultChannelIds = {};
  bool _adminVaultUnavailable = false;
  final _telegramChanges = _StoreSignal();
  final _channelReadChanges = _StoreSignal();
  final _pendingChannelReadCursors = <int, int>{};
  Timer? _channelReadTimer;
  int _channelReadDelaySeconds = 5;
  final List<void Function(bool immediate)> _syncListeners = [];
  Map<String, Object?> _settings = {};
  Map<String, Object?> _userSettings = {};
  Future<void> _writes = Future<void>.value();
  Timer? _quietHistoryTimer;
  int _quietHistoryDelaySeconds = 1;
  final _pendingQuietHistoryIds = <String>{};
  List<LocalProfile> _profiles = [];
  String _current = 'default';
  bool? _forceLogin;
  bool _locked = false;
  bool _disposed = false;
  bool _erased = false;
  String? _configurationError;
  String? _incognitoSource;
  String? _lastNonAdultSource;
  int _epoch = 0;
  int _failures = 0;
  DateTime _retryAfter = DateTime(2000);
  final _appearanceChanges = _StoreSignal();
  final _sessionChanges = _StoreSignal();
  final _historyChanges = _StoreSignal();
  final _followChanges = _StoreSignal();
  final _searchChanges = _StoreSignal();
  final _sourceChanges = _StoreSignal();
  final _layoutChanges = _StoreSignal();
  final _preferenceChanges = _StoreSignal();
  bool _storeInitialized = false;
  bool _sourcesIncomplete = false;
  Set<String> _incompleteShards = {};
  Set<String> get incompleteSyncShards => Set.unmodifiable(_incompleteShards);
  final _recoveredCorruptFiles = <String>[];
  int _recoveredCorruptRecordCount = 0;

  Listenable get appearanceListenable => _appearanceChanges;
  Listenable get sessionListenable => _sessionChanges;
  Listenable get historyListenable => _historyChanges;
  Listenable get followListenable => _followChanges;
  Listenable get searchListenable => _searchChanges;
  Listenable get sourceListenable => _sourceChanges;
  Listenable get layoutListenable => _layoutChanges;
  Listenable get preferencesListenable => _preferenceChanges;

  List<String> get recoveredCorruptFiles =>
      List.unmodifiable(_recoveredCorruptFiles);
  int get recoveredCorruptRecordCount => _recoveredCorruptRecordCount;

  Future<void> _initialize() async {
    try {
      await _load();
    } on FileSystemException catch (error) {
      DiaryService.add('[存储] 读写本地记录失败，原有记录已保留：$error');
      _block(_unreadable);
    }
  }

  Future<void> _load() async {
    try {
      if (!await _persistence.exists()) {
        if (_storeInitialized) {
          _block(_blocked);
          return;
        }
        await _migrate();
      }
      _storeInitialized = true;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    _sourcesIncomplete = false;
    final settings = await _readFile(
      _settingsFile,
      onFallback: () => _sourcesIncomplete = true,
    );
    if (settings != null && settings is! Map) _sourcesIncomplete = true;
    _settings = _map(settings)
      ..removeWhere((key, _) => _retiredKeys.contains(key));
    SourceSite.arrange(sourceOrder);
    try {
      final users = await _readFile(_usersFile);
      if (users is! Map) throw FormatException(tr('用户配置无效'));
      _profiles = _readProfiles(users['profiles']);
      _current = users['active'] is String
          ? users['active'] as String
          : 'default';
      _forceLogin = users['forceLogin'] is bool
          ? users['forceLogin'] as bool
          : null;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    if (!_profiles.any((profile) => profile.id == _current)) {
      _current = _profiles.firstWhere((profile) => profile.admin).id;
    }
    _configurationError = null;
    _locked =
        (forceLogin && profile.protected) ||
        (_forceLogin == true && _profiles.length > 1);
    _commitUser(await _readUser(_current));
    if (!profile.admin) {
      final admin = await _readUser('default');
      _updateAdminVaultChannels(admin.telegram);
      _adminVaultUnavailable = admin.incomplete.contains('channels');
    }
    await _syncPendingModuleRepositories();
  }

  bool get hasPendingModuleRepositories =>
      _settings.containsKey(_pendingRepositories);

  Future<void> _syncPendingModuleRepositories() async {
    final backup = _moduleBackup;
    if (backup == null || !hasPendingModuleRepositories) return;
    try {
      final repositories = readModuleRepositoryBackup(
        _settings[_pendingRepositories],
      );
      await backup.save(repositories);
      final committed = {..._settings}..remove(_pendingRepositories);
      await _write(_settingsFile, committed);
      _settings = committed;
    } catch (_) {
      DiaryService.add(tr('用户数据已恢复，订阅源尚未保存，下次启动时将自动重试。'));
    }
  }

  Future<void> _migrate() async {
    final snapshot = LocalSnapshot(preferences);
    String? text(String key) => snapshot.getString(key);
    T decoded<T>(String? raw, T fallback) {
      try {
        final value = raw == null ? null : jsonDecode(raw);
        return value is T ? value : fallback;
      } catch (_) {
        return fallback;
      }
    }

    String key(String name, String id) =>
        id == 'default' ? name : 'profile.$id.$name';
    final rawProfiles = text('profiles');
    if (rawProfiles == null &&
        (text('activeProfile') != null ||
            snapshot.values.keys.any((key) => key.startsWith('profile.')))) {
      throw FormatException(tr('已有用户配置缺失'));
    }
    final profiles = rawProfiles == null
        ? [LocalProfile(id: 'default', name: tr('管理员'), admin: true)]
        : _readProfiles(jsonDecode(rawProfiles));
    final contents = <String, Object?>{
      _settingsFile: {
        'displayMode': ?text('displayMode'),
        'themeMode': ?text('themeMode'),
        'sourceSwitches': decoded<Map>(text('sourceSwitches'), {}),
        'pinnedSources': decoded<List>(text('pinnedSources'), []),
        'sourceGroups': decoded<Map>(text('sourceGroups'), {}),
        'exportAfterDownload': ?snapshot.getBool('autoExport'),
        if (snapshot.values['historyTab'] case final bool value)
          'historyTab': value,
        if (preferences.get('historyTab') case final bool value)
          'historyTab': value,
        for (final entry in _movedFlags.entries)
          if (preferences.get(entry.key) case final bool value)
            entry.value: value,
        for (final name in _movedTexts)
          if (preferences.get(name) case final String value) name: value,
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': text('activeProfile') ?? 'default',
        'forceLogin': ?snapshot.getBool('forceLogin'),
      },
    };
    for (final profile in profiles) {
      final id = profile.id;
      final checks = preferences.get('followChecks.$id');
      contents.addAll({
        _userFile(id, 'history'): readJsonList(text(key('history', id))),
        _userFile(id, 'favorites'): {
          'favorites': readJsonList(text(key('favorites', id))),
          'followStates': decoded<Map>(text(key('followStates', id)), {}),
        },
        _userFile(id, 'followChecks'): decoded<Map>(
          checks is String ? checks : null,
          {},
        ),
        _userFile(id, 'settings'): {
          'source': ?text(key('source', id)),
          'playback': decoded<Map>(text(key('playback', id)), {}),
          'downloadPreferences': decoded<Map>(
            text(key('downloadPreferences', id)),
            {},
          ),
          'recentSearches': decoded<List>(text(key('recentSearches', id)), []),
        },
      });
    }
    await _persistence.replaceAll(contents);
    await _removeLegacy();
  }

  Future<void> _removeLegacy() async {
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key) ||
          _movedFlags.containsKey(key) ||
          _movedTexts.contains(key)) {
        await preferences.remove(key);
      }
    }
  }

  Future<Object?> _readFile(
    String name, {
    void Function()? onFallback,
    _LoadedUser? user,
  }) async {
    try {
      return await _persistence.read(name, onFallback: onFallback);
    } on FormatException {
      onFallback?.call();
      if (name.endsWith('/history.json') || name.endsWith('/favorites.json')) {
        final files = user?.corruptFiles ?? _recoveredCorruptFiles;
        if (!files.contains(name)) files.add(name);
      }
      DiaryService.add('[存储] $name 内容无法解析，已改名保留，等待重新读取');
      await _persistence.quarantine(name).catchError((Object _) {});
      return null;
    }
  }

  Future<({List<Object?> favorites, Map<String, Object?> states})>
  _readFavorites(String id, {_LoadedUser? user}) async {
    void fallback() => user?.incomplete.add('follows');
    final data = await _readFile(
      _userFile(id, 'favorites'),
      onFallback: fallback,
      user: user,
    );
    if (data != null &&
        data is! List &&
        (data is! Map || data['favorites'] is! List)) {
      fallback();
    }
    if (data is Map) {
      return (
        favorites: _list(data['favorites']),
        states: _map(data['followStates']),
      );
    }
    return (
      favorites: _list(data),
      states: _map(
        await _readFile(_userFile(id, 'followStates'), onFallback: fallback),
      ),
    );
  }

  Future<_LoadedUser> _readUser(String id) async {
    final user = _LoadedUser();
    if (_sourcesIncomplete &&
        _profiles.any((profile) => profile.id == id && profile.admin)) {
      user.incomplete.add('sources');
    }
    void historyFallback() => user.incomplete.add('history');
    void settingsFallback() => user.incomplete.addAll({'follows', 'prefs'});
    void invalidRow(String shard) {
      user.invalidRecords++;
      user.incomplete.add(shard);
    }

    final marker = _userFile(id, 'syncIncomplete');
    final loaded = await Future.wait<Object?>([
      _readFile(_userFile(id, 'settings'), onFallback: settingsFallback),
      _readFile(
        _userFile(id, 'history'),
        onFallback: historyFallback,
        user: user,
      ),
      _readFavorites(id, user: user),
      _readFile(_userFile(id, 'followChecks')),
      _readFile(
        _userFile(id, 'syncMeta'),
        onFallback: () => user.incomplete.addAll({'history', 'follows'}),
      ),
      _readFile(
        marker,
        onFallback: () =>
            user.incomplete.addAll({'history', 'follows', 'prefs'}),
      ),
    ]);
    final previous = _list(loaded[5]).whereType<String>().toSet();
    user.incomplete.addAll(previous);
    user.settings = _map(loaded[0]);
    final searches = user.settings['recentSearches'];
    if (loaded[0] != null && loaded[0] is! Map ||
        searches != null &&
            (searches is! List || searches.any((entry) => entry is! String))) {
      settingsFallback();
    }
    if (loaded[1] != null && loaded[1] is! List) historyFallback();
    for (final row in _rows(
      loaded[1],
      onInvalid: () => invalidRow('history'),
    )) {
      try {
        final entry = WatchEntry.fromJson(row);
        if (entry.drama.id.isEmpty) {
          invalidRow('history');
          continue;
        }
        user.history[entry.drama.id] = entry;
      } catch (_) {
        invalidRow('history');
      }
    }
    final collection =
        loaded[2] as ({List<Object?> favorites, Map<String, Object?> states});
    for (final row in _rows(
      collection.favorites,
      onInvalid: () => invalidRow('follows'),
    )) {
      try {
        final drama = Drama.fromJson(row);
        if (drama.id.isEmpty) {
          invalidRow('follows');
          continue;
        }
        user.favorites[drama.id] = drama;
      } catch (_) {
        invalidRow('follows');
      }
    }
    for (final drama in user.favorites.values) {
      try {
        user.states[drama.id] = FollowState.fromJson(
          Map<String, dynamic>.from(collection.states[drama.id] as Map),
        );
      } catch (_) {
        if (collection.states.containsKey(drama.id)) invalidRow('follows');
        user.states[drama.id] = FollowState.initial(drama);
      }
    }
    final checks = _map(loaded[3]);
    for (final entry in checks.entries) {
      try {
        user.checks[entry.key] = FollowCheck.fromJson(entry.value);
      } catch (_) {}
    }
    try {
      user.meta = SyncMeta.fromJson(loaded[4]);
    } catch (_) {
      user.meta = const SyncMeta();
      user.incomplete.addAll({'history', 'follows'});
    }
    final channels = await _readFile(
      _userFile(id, 'channels'),
      onFallback: () => user.incomplete.add('channels'),
      user: user,
    );
    if (channels != null) {
      try {
        user.telegram = TelegramStore.fromJson(
          Map<String, dynamic>.from(channels as Map),
        );
      } catch (error) {
        user.incomplete.add('channels');
        user.invalidRecords++;
        DiaryService.add('[存储] Telegram 频道配置无效，已保留原文件，等待同步恢复：$error');
      }
    }
    if (!setEquals(previous, user.incomplete)) {
      await _persistence.write(marker, user.incomplete.toList());
    }
    return user;
  }

  void _commitUser(_LoadedUser user) {
    _cancelChannelReadCursors();
    _historyCache = null;
    _favoritesCache = null;
    _incompleteShards = user.incomplete;
    _recoveredCorruptFiles
      ..clear()
      ..addAll(user.corruptFiles);
    _recoveredCorruptRecordCount = user.invalidRecords;
    _history = {
      for (final entry in _orderedHistory(user.history.values))
        entry.drama.id: entry,
    };
    _favorites = user.favorites;
    _followStates = user.states;
    _followChecks = user.checks;
    _syncMeta = user.meta;
    _telegram = user.telegram;
    _telegramVaultUnlocked = false;
    _telegramVaultEpoch++;
    if (profile.admin) {
      _updateAdminVaultChannels(_telegram);
      _adminVaultUnavailable = user.incomplete.contains('channels');
    }
    _userSettings = user.settings;
    _incognitoSource = null;
    _lastNonAdultSource = null;
    final savedSource = _userSettings['source'];
    if (savedSource is String &&
        allowsSource(savedSource) &&
        !SourceSite.isAdult(savedSource)) {
      _lastNonAdultSource = savedSource;
    }
  }

  static List<LocalProfile> _readProfiles(dynamic records) {
    final profiles = (records as List)
        .map(
          (row) => LocalProfile.fromJson(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
    if (profiles.isEmpty ||
        profiles.length > 20 ||
        profiles.map((profile) => profile.id).toSet().length !=
            profiles.length ||
        profiles.where((profile) => profile.admin).length != 1) {
      throw FormatException(tr('用户配置无效'));
    }
    return profiles;
  }

  void _block(String message) {
    _cancelQuietHistory();
    _cancelChannelReadCursors();
    _telegram = const TelegramStore();
    _configurationError = message;
    _incompleteShards = {};
    _locked = true;
    _profiles = [
      LocalProfile(id: 'default', name: tr('配置待恢复'), download: false),
    ];
    _current = 'default';
    _forceLogin = null;
    _history.clear();
    _favoritesCache = null;
    _favorites.clear();
    _followStates.clear();
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    _incognitoSource = null;
    _lastNonAdultSource = null;
    _epoch++;
    _historyCache = null;
  }

  void _notify([Set<_StoreChannel> channels = const {}]) {
    if (channels.isEmpty ||
        channels.any(
          (channel) =>
              channel == _StoreChannel.history ||
              channel == _StoreChannel.session ||
              channel == _StoreChannel.source,
        )) {
      _historyCache = null;
    }
    if (channels.isEmpty ||
        channels.any(
          (channel) =>
              channel == _StoreChannel.follow ||
              channel == _StoreChannel.session ||
              channel == _StoreChannel.source,
        )) {
      _favoritesCache = null;
    }
    if (_disposed) return;
    notifyListeners();
    for (final channel in channels) {
      switch (channel) {
        case _StoreChannel.appearance:
          _appearanceChanges.emit();
        case _StoreChannel.session:
          _telegramVaultUnlocked = false;
          _telegramVaultEpoch++;
          _sessionChanges.emit();
          _telegramChanges.emit();
        case _StoreChannel.history:
          _historyChanges.emit();
        case _StoreChannel.follow:
          _followChanges.emit();
        case _StoreChannel.search:
          _searchChanges.emit();
        case _StoreChannel.source:
          _sourceChanges.emit();
        case _StoreChannel.layout:
          _layoutChanges.emit();
        case _StoreChannel.preferences:
          _preferenceChanges.emit();
      }
    }
  }

  void addSyncListener(void Function(bool immediate) listener) {
    _syncListeners.add(listener);
  }

  void removeSyncListener(void Function(bool immediate) listener) {
    _syncListeners.remove(listener);
  }

  void _notifySync({required bool immediate}) {
    if (_disposed) return;
    for (final listener in List.of(_syncListeners)) {
      listener(immediate);
    }
  }

  void sourcesChanged() => _notify({
    _StoreChannel.source,
    _StoreChannel.history,
    _StoreChannel.follow,
  });

  ({Map<String, int> follows, Map<String, int> history})
  missingSourceRecords() {
    Map<String, int> count(Iterable<String> sources) {
      final counts = <String, int>{};
      for (final source in sources) {
        if (!SourceSite.isAvailable(source)) {
          counts[source] = (counts[source] ?? 0) + 1;
        }
      }
      return counts;
    }

    if (locked) return (follows: const {}, history: const {});
    return (
      follows: count(_favorites.values.map((drama) => drama.source)),
      history: count(_history.values.map((entry) => entry.drama.source)),
    );
  }

  Future<void> _write(String name, Object? value, {bool flush = true}) =>
      _persist(() => _persistence.write(name, value, flush: flush));

  Future<void> _persist(Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {
      throw StateError(tr('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
  }

  String? get configurationError => _configurationError;
  List<LocalProfile> get profiles => List.unmodifiable(_profiles);
  LocalProfile get profile =>
      _profiles.firstWhere((profile) => profile.id == _current);
  bool get locked => _locked || _configurationError != null;
  int get profileEpoch => _epoch;
  bool get forceLogin {
    if (_configurationError != null) return true;
    final admin = _profiles.firstWhere((profile) => profile.admin);
    return _forceLogin ?? admin.protected;
  }

  bool get canDownload => !locked && (profile.admin || profile.download);
  bool get canBrowse => !locked && (profile.admin || profile.browse);
  bool get canManageOtherFollows =>
      !locked && profile.admin && _profiles.any((profile) => !profile.admin);
  bool get adminProtected =>
      _profiles.firstWhere((profile) => profile.admin).protected;

  DateTime get passwordRetryAfter => _retryAfter;

  Future<void> verifyAdmin(String pin) => _queue(
    () => _checkPin(_profiles.firstWhere((profile) => profile.admin), pin),
  );

  Future<List<String>> eraseAll(Future<List<String>> Function() wipe) async {
    var leftover = const <String>[];
    await _queue(() async {
      _requireAdmin();
      await _flushQuietHistory();
      _cancelChannelReadCursors();
      leftover = await wipe();
      _erased = true;
      await preferences.clear();
    });
    return leftover;
  }

  bool allowsSource(String source) =>
      !locked &&
      SourceSite.isAvailable(source) &&
      profile.allows(source) &&
      sourceEnabled(source);
  bool allowsPlaybackSource(String source) => allowsSource(source);
  List<SourceSite> get sources =>
      SourceSite.values.where((site) => allowsSource(site.id)).toList();
  List<SourceSite> get permittedSources => [
    for (final site in SourceSite.values)
      if (!locked && profile.allows(site.id)) site,
  ];

  bool sourceEnabled(String source) => switch (_settings['sourceSwitches']) {
    final Map switches when switches[source] is bool =>
      switches[source] as bool,
    _ => true,
  };

  Map<String, bool> get _sourceSwitches => {
    for (final entry in _map(_settings['sourceSwitches']).entries)
      if (validSourceId(entry.key))
        if (entry.value case final bool enabled) entry.key: enabled,
  };

  Future<void> setSourceEnabled(String source, bool enabled) =>
      setSourcesEnabledBatch([source], enabled);

  Future<void> setSourcesEnabledBatch(Iterable<String> sources, bool enabled) {
    final ids = sources.toSet();
    return _editSourceSettings(() async {
      if (ids.any((id) => !validSourceId(id) || !SourceSite.isAvailable(id))) {
        throw StateError(tr('站源无效'));
      }
      final switches = _sourceSwitches;
      if (ids.every((id) => switches[id] == enabled)) return;
      final updated = {
        for (final id in ids) id: enabled,
        for (final entry in switches.entries)
          if (!ids.contains(entry.key)) entry.key: entry.value,
      };
      await _saveSettings(
        {..._settings, 'sourceSwitches': _limitSourceSwitches(updated)},
        channels: {
          _StoreChannel.source,
          _StoreChannel.history,
          _StoreChannel.follow,
        },
      );
    });
  }

  Set<String> get pinnedSources =>
      _limitedSourceIds(_list(_settings['pinnedSources']).whereType<String>());

  bool isSourcePinned(String source) => pinnedSources.contains(source);

  Future<void> setSourcePinned(String source, bool pinned) =>
      _editSourceSettings(() async {
        if (!validSourceId(source)) throw StateError(tr('站源无效'));
        final ids = pinnedSources;
        final changed = pinned ? ids.add(source) : ids.remove(source);
        if (!changed) return;
        if (ids.length > _maxSourceSettings) {
          throw StateError(tr('置顶站源最多 {0} 个', [_maxSourceSettings]));
        }
        await _saveSettings(
          {..._settings, 'pinnedSources': ids.toList()},
          channels: {_StoreChannel.source},
        );
      });

  Map<String, String> get _sourceGroups {
    final groups = <String, String>{};
    for (final entry in _map(_settings['sourceGroups']).entries) {
      if (!validSourceId(entry.key)) continue;
      final name = _sourceGroupName(entry.value);
      if (name.isEmpty) continue;
      groups[entry.key] = name;
      if (groups.length == _maxSourceSettings) break;
    }
    return groups;
  }

  String sourceGroupOf(String source) =>
      validSourceId(source) ? (_sourceGroups[source] ?? '') : '';

  List<String> get customSourceGroupNames =>
      _sourceGroups.values.toSet().toList()..sort();

  Future<void> setSourceGroup(String source, String groupName) =>
      _editSourceSettings(() async {
        if (!validSourceId(source)) throw StateError(tr('站源无效'));
        final name = groupName.trim();
        if (name.characters.length > sourceGroupNameLimit) {
          throw StateError(tr('分组名称最多 {0} 个字符', [sourceGroupNameLimit]));
        }
        final groups = _sourceGroups;
        if ((groups[source] ?? '') == name) return;
        if (name.isEmpty) {
          groups.remove(source);
        } else {
          groups[source] = name;
        }
        if (groups.length > _maxSourceSettings) {
          throw StateError(tr('最多为 {0} 个站源设置分组', [_maxSourceSettings]));
        }
        await _saveSettings(
          {..._settings, 'sourceGroups': groups},
          channels: {_StoreChannel.source},
        );
      });

  List<String> get sourceOrder => _limitedSourceIds(
    _list(_settings['sourceOrder']).whereType<String>(),
  ).toList();

  Future<void> setSourceOrder(List<String> order) {
    if (order.any((id) => !validSourceId(id))) {
      return Future.error(StateError(tr('站源无效')));
    }
    return _editSourceSettings(() async {
      final merged = {
        ...order,
        ...sourceOrder,
      }.take(_maxSourceSettings).toList();
      await _saveSettings(
        {..._settings, 'sourceOrder': merged},
        channels: {_StoreChannel.source},
      );
    });
  }

  Future<void> _editSourceSettings(Future<void> Function() edit) {
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      await edit();
    });
  }

  List<String> _restoredModules = const [];
  BackupPackages? _restoredPackages;

  List<String> get restoredModules => _restoredModules;
  BackupPackages? get restoredPackages => _restoredPackages;

  List<String> takeRestoredModules({List<String> keep = const []}) {
    final modules = _restoredModules;
    _restoredModules = List.unmodifiable(keep);
    _restoredPackages = null;
    return modules;
  }

  Map<String, FollowCheck> get followChecks => Map.of(_followChecks);

  Future<void> saveFollowChecks(
    Map<String, FollowCheck> checks, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final kept = {
      for (final entry in _followChecks.entries)
        if (_favorites[entry.key] case final drama?
            when isIncognito(drama.source))
          entry.key: entry.value,
      for (final entry in checks.entries)
        if (_favorites[entry.key] case final drama?
            when !isIncognito(drama.source))
          entry.key: entry.value,
    };
    await _write(_userFile(_current, 'followChecks'), {
      for (final entry in kept.entries) entry.key: entry.value.toJson(),
    });
    _followChecks = kept;
  });

  List<WatchEntry> get history {
    final revision = SourceSite.revision;
    final cached = _historyCache;
    if (cached != null &&
        cached.sourceRevision == revision &&
        cached.epoch == _epoch) {
      return cached.entries;
    }
    final sorted = List<WatchEntry>.unmodifiable(
      _history.values.where((entry) => allowsSource(entry.drama.source)),
    );
    _historyCache = (sourceRevision: revision, epoch: _epoch, entries: sorted);
    return sorted;
  }

  List<Drama> get favorites {
    final revision = SourceSite.revision;
    final cached = _favoritesCache;
    if (cached != null &&
        cached.sourceRevision == revision &&
        cached.epoch == _epoch) {
      return cached.entries;
    }
    final entries = <Drama>[
      for (final drama in _favorites.values)
        if (allowsSource(drama.source)) drama,
    ];
    for (
      var left = 0, right = entries.length - 1;
      left < right;
      left++, right--
    ) {
      final current = entries[left];
      entries[left] = entries[right];
      entries[right] = current;
    }
    final sorted = List<Drama>.unmodifiable(entries);
    _favoritesCache = (
      sourceRevision: revision,
      epoch: _epoch,
      entries: sorted,
    );
    return sorted;
  }

  WatchEntry? watched(String id) {
    final entry = _history[id];
    return entry != null && allowsPlaybackSource(entry.drama.source)
        ? entry
        : null;
  }

  bool isFavorite(String id) =>
      _favorites[id] != null && allowsSource(_favorites[id]!.source);
  FollowState? following(String id) =>
      isFavorite(id) ? _followStates[id] : null;

  bool _backupFlag(String key) => switch (_settings[key]) {
    final bool value => value,
    _ => _backupFlagDefaults[key]!,
  };

  String get displayMode {
    final value = _settings['displayMode'];
    return _displayModes.contains(value) ? value as String : 'auto';
  }

  String get themeMode {
    final value = _settings['themeMode'];
    return _themeModes.contains(value) ? value as String : 'system';
  }

  String get language {
    final value = _settings['language'];
    return _languages.contains(value) ? value as String : 'zh';
  }

  bool get followSystemColor => _backupFlag('followSystemColor');
  ThemeColor get themeColor =>
      ThemeColor.byName(_settings['themeColor']) ?? ThemeColor.orange;
  bool get sideBarExpanded => preferences.getBool('sideBarExpanded') ?? true;
  bool get playerWide => preferences.getBool('playerWide') ?? false;
  double get playerVolume => preferences.getDouble('playerVolume') ?? 100;
  ({double left, double top, double extent})? get miniWindow {
    final values = preferences
        .getString('miniWindow')
        ?.split(',')
        .map(double.tryParse)
        .toList();
    if (values == null || values.length != 3 || values.contains(null)) {
      return null;
    }
    return (left: values[0]!, top: values[1]!, extent: values[2]!);
  }

  bool get televisionKeyboard => _backupFlag('televisionKeyboard');
  bool get historyTab => _backupFlag('historyTab');
  bool get exploreBanner => _backupFlag('exploreBanner');
  PhoneListLayout get phoneListLayout =>
      _phoneListLayouts[_settings['phoneListLayout']] ??
      PhoneListLayout.threeColumns;
  bool get pureBlack => _backupFlag('pureBlack');
  bool get largeTextMode => _backupFlag('largeTextMode');
  String get glassEffectMode {
    if (preferences.get('glassEffectMode') is! String) return 'auto';
    final mode = preferences.getString('glassEffectMode');
    return _glassEffectModes.contains(mode) ? mode! : 'auto';
  }

  bool get translateContent => _backupFlag('translateContent');
  bool get blurCoversButton => _backupFlag('blurCoversButton');
  String get blurCoversLaunch => switch (_settings['blurCoversLaunch']) {
    final String mode when coverBlurLaunchModes.containsKey(mode) => mode,
    _ => switch (_settings['blurCoversOnLaunch']) {
      true => 'all',
      false => 'off',
      _ => 'adult',
    },
  };
  bool get blurAllCovers => _backupFlag('blurAllCovers');
  bool get autoExport => _backupFlag('exportAfterDownload');
  bool get deleteAfterAutoExport => _backupFlag('deleteAfterAutoExport');
  bool get deleteAfterManualExport => _backupFlag('deleteAfterManualExport');
  int get acceptedTerms => switch (_settings['acceptedTerms']) {
    final int version => version,
    _ => 0,
  };

  String get incognitoBrowse {
    if (locked) return 'off';
    final value = _userSettings['incognitoBrowse'];
    return value is String && incognitoBrowseModes.containsKey(value)
        ? value
        : 'off';
  }

  bool isIncognito(String source) => switch (incognitoBrowse) {
    'all' => true,
    'adult' => SourceSite.isAdult(source),
    _ => false,
  };

  String get source {
    if (locked) return '';
    final transient = _incognitoSource;
    if (transient != null && allowsSource(transient)) return transient;
    final value = _userSettings['source'];
    final saved = value is String && allowsSource(value) ? value : null;
    if (saved != null &&
        !(incognitoBrowse == 'adult' && SourceSite.isAdult(saved))) {
      return saved;
    }
    if (incognitoBrowse == 'adult') {
      final safe = sources.where((site) => !site.adult).firstOrNull?.id;
      if (safe != null) return safe;
    }
    return sources.firstOrNull?.id ?? '';
  }

  DownloadPreferences get downloadPreferences {
    if (locked) return const DownloadPreferences();
    try {
      return DownloadPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['downloadPreferences'] as Map),
      );
    } catch (_) {
      return const DownloadPreferences();
    }
  }

  Object? _playbackSettings;
  PlaybackPreferences _decodedPlayback = const PlaybackPreferences();

  PlaybackPreferences get playbackPreferences {
    if (locked) return const PlaybackPreferences();
    final raw = _userSettings['playback'];
    if (!identical(raw, _playbackSettings)) {
      _playbackSettings = raw;
      try {
        _decodedPlayback = PlaybackPreferences.fromJson(
          Map<String, dynamic>.from(raw as Map),
        );
      } catch (_) {
        _decodedPlayback = const PlaybackPreferences();
      }
    }
    return _decodedPlayback;
  }

  List<SavedCastDevice> get savedCastDevices {
    final devices = <SavedCastDevice>[];
    for (final row in _rows(_settings['savedCastDevices'])) {
      try {
        final device = SavedCastDevice.fromJson(row);
        if (device.id.isNotEmpty) devices.add(device);
      } catch (_) {}
    }
    final ordered = devices.indexed.toList()
      ..sort((a, b) {
        final order = b.$2.lastUsedAt.compareTo(a.$2.lastUsedAt);
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
    final saved = <SavedCastDevice>[];
    for (final (_, device) in ordered) {
      final udn = normalizeCastUdn(device.udn);
      if (saved.any(
        (entry) =>
            entry.id == device.id ||
            udn.isNotEmpty && normalizeCastUdn(entry.udn) == udn,
      )) {
        continue;
      }
      saved.add(device);
      if (saved.length == 8) break;
    }
    return List.unmodifiable(saved);
  }

  Future<void> rememberCastDevice(CastDevice device, {bool manual = false}) {
    if (device.id.isEmpty) return Future.value();
    return _setting('savedCastDevices', () {
      final devices = savedCastDevices;
      final normalizedUdn = normalizeCastUdn(device.udn);
      bool matches(SavedCastDevice entry) =>
          entry.id == device.id ||
          normalizedUdn.isNotEmpty &&
              normalizeCastUdn(entry.udn) == normalizedUdn;
      final previous = devices.where(matches).toList();
      var lastUsedAt = DateTime.now();
      final latest = devices.firstOrNull?.lastUsedAt;
      if (latest != null && !lastUsedAt.isAfter(latest)) {
        lastUsedAt = latest.add(const Duration(microseconds: 1));
      }
      final saved = SavedCastDevice(
        id: device.id,
        udn: device.udn.trim().isNotEmpty
            ? device.udn.trim()
            : previous.firstOrNull?.udn.trim() ?? '',
        name: device.name,
        hasVolume: device.hasVolume,
        manual: manual || previous.any((entry) => entry.manual),
        lastUsedAt: lastUsedAt,
      );
      return [
        saved.toJson(),
        ...devices
            .where((entry) => !matches(entry))
            .take(7)
            .map((entry) => entry.toJson()),
      ];
    }, channels: {_StoreChannel.preferences});
  }

  Future<void> removeSavedCastDevice(String id) => _setting(
    'savedCastDevices',
    () => [
      for (final device in savedCastDevices)
        if (device.id != id) device.toJson(),
    ],
    channels: {_StoreChannel.preferences},
  );

  String get castRelayMode => switch (_settings['castRelayMode']) {
    'relay' => 'relay',
    'direct' => 'direct',
    _ => 'auto',
  };

  Future<void> setCastRelayMode(String mode) =>
      const {'auto', 'relay', 'direct'}.contains(mode)
      ? _setting('castRelayMode', mode, channels: {_StoreChannel.preferences})
      : Future.value();

  bool get castKeepAliveAudio => _settings['castKeepAliveAudio'] != false;

  Future<void> setCastKeepAliveAudio(bool enabled) => _setting(
    'castKeepAliveAudio',
    enabled,
    channels: {_StoreChannel.preferences},
  );

  List<String> get recentSearches {
    if (locked) return const [];
    return _list(
      _userSettings['recentSearches'],
    ).whereType<String>().take(webDavMaxRecentSearches).toList();
  }

  Future<void> _saveSettings(
    Map<String, Object?> settings, {
    Set<_StoreChannel> channels = const {},
  }) async {
    await _write(_settingsFile, settings);
    _settings = settings;
    SourceSite.arrange(sourceOrder);
    _notify(channels);
    if (channels.contains(_StoreChannel.source)) _notifySync(immediate: true);
  }

  Future<void> _setting(
    String key,
    Object valueOrUpdate, {
    Set<_StoreChannel> channels = const {},
  }) => _queue(
    () => _saveSettings({
      ..._settings,
      key: valueOrUpdate is Object Function() ? valueOrUpdate() : valueOrUpdate,
    }, channels: channels),
  );

  Future<void> _userSetting(
    String key,
    Object value, {
    Set<_StoreChannel> channels = const {},
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, key: value};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify(channels);
      if (key == 'playback' || key == 'downloadPreferences') {
        _notifySync(immediate: true);
      }
    });
  }

  Future<void> rememberSearch(String text, {String source = ''}) {
    final query = text.trim();
    if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) {
      return Future.value();
    }
    final epoch = _epoch;
    return _queue(() async {
      final incognito = source.isNotEmpty
          ? isIncognito(source)
          : incognitoBrowse == 'all';
      if (locked || incognito || epoch != _epoch) return;
      final key = recentSearchKey(query);
      final entries = [
        query,
        ...recentSearches.where((entry) => recentSearchKey(entry) != key),
      ].take(webDavMaxRecentSearches).toList();
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxUpdated = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final updatedAt = nowMs > maxUpdated ? nowMs : maxUpdated + 1;
      final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
      final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
      searchUpdated[key] = updatedAt;
      searchDeleted.remove(key);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: searchUpdated,
          searchDeletedAt: searchDeleted,
        ),
      );
      _notify({_StoreChannel.search});
      _notifySync(immediate: true);
    });
  }

  Future<void> clearRecentSearches() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, 'recentSearches': const <String>[]};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxExisting = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final clearedAt = nowMs > maxExisting ? nowMs : maxExisting + 1;
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: const {},
          searchDeletedAt: const {},
          searchClearedAt: clearedAt,
        ),
      );
      _notify({_StoreChannel.search});
      _notifySync(immediate: true);
    });
  }

  Future<void> forgetSearch(String query) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final current = recentSearches;
      final entries = [
        for (final entry in current)
          if (entry != query) entry,
      ];
      if (entries.length == current.length) return;
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final trimmed = query.trim();
      if (trimmed.isNotEmpty) {
        final key = recentSearchKey(trimmed);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
        final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
        final prevAt = searchUpdated.remove(key) ?? 0;
        searchDeleted[key] = nowMs > prevAt ? nowMs : prevAt + 1;
        await _saveSyncMeta(
          _syncMeta.copyWith(
            searchUpdatedAt: searchUpdated,
            searchDeletedAt: searchDeleted,
          ),
        );
      }
      _notify({_StoreChannel.search});
      _notifySync(immediate: true);
    });
  }

  Future<void> setForceLogin(bool value) => _queue(() async {
    _requireAdmin();
    await _saveUsers(_profiles, _current, value);
    _forceLogin = value;
    _notify({_StoreChannel.session});
  });

  Future<void> setSource(String value) {
    if (!allowsSource(value)) {
      return Future.error(StateError(tr('当前用户没有此站源权限')));
    }
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (!allowsSource(value)) throw StateError(tr('当前用户没有此站源权限'));
      if (isIncognito(value)) {
        _incognitoSource = value;
        _notify({_StoreChannel.source});
        return;
      }
      final settings = {..._userSettings, 'source': value};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _incognitoSource = null;
      if (!SourceSite.isAdult(value)) _lastNonAdultSource = value;
      _notify({_StoreChannel.source});
    });
  }

  Future<void> setIncognitoBrowse(String value) {
    if (!incognitoBrowseModes.containsKey(value)) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, 'incognitoBrowse': value};
      var nextTransient = _incognitoSource;
      if (value == 'adult') {
        final saved = _userSettings['source'];
        if (saved is String && SourceSite.isAdult(saved)) {
          final fallback =
              _lastNonAdultSource != null &&
                  allowsSource(_lastNonAdultSource!) &&
                  !SourceSite.isAdult(_lastNonAdultSource!)
              ? _lastNonAdultSource
              : sources.where((site) => !site.adult).firstOrNull?.id;
          if (fallback != null) {
            settings['source'] = fallback;
            if (nextTransient == null && allowsSource(saved)) {
              nextTransient = saved;
            }
          }
        }
      }
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _incognitoSource =
          nextTransient != null &&
              allowsSource(nextTransient) &&
              isIncognito(nextTransient)
          ? nextTransient
          : null;
      _notify({_StoreChannel.source, _StoreChannel.session});
    });
  }

  Future<void> setDisplayMode(String value) => _displayModes.contains(value)
      ? _setting('displayMode', value, channels: {_StoreChannel.appearance})
      : Future.value();
  Future<void> setThemeMode(String value) => _themeModes.contains(value)
      ? _setting('themeMode', value, channels: {_StoreChannel.appearance})
      : Future.value();
  Future<void> setLanguage(String value) => _languages.contains(value)
      ? _setting('language', value, channels: {_StoreChannel.appearance})
      : Future.value();
  Future<void> setFollowSystemColor(bool value) => _setting(
    'followSystemColor',
    value,
    channels: {_StoreChannel.appearance},
  );
  Future<void> setThemeColor(ThemeColor value) =>
      _setting('themeColor', value.name, channels: {_StoreChannel.appearance});
  Future<void> setSideBarExpanded(bool value) => _queue(() async {
    await preferences.setBool('sideBarExpanded', value);
    _notify({_StoreChannel.layout});
  });
  Future<void> setPlayerWide(bool value) => _queue(() async {
    await preferences.setBool('playerWide', value);
    _notify({_StoreChannel.layout});
  });
  Future<void> setPlayerVolume(double value) => _queue(() async {
    await preferences.setDouble('playerVolume', value);
    _notify({_StoreChannel.preferences});
  });
  Future<void> setMiniWindow(
    ({double left, double top, double extent}) value,
  ) => _queue(() async {
    await preferences.setString(
      'miniWindow',
      '${value.left},${value.top},${value.extent}',
    );
    _notify({_StoreChannel.preferences});
  });
  Future<void> setTelevisionKeyboard(bool value) => _setting(
    'televisionKeyboard',
    value,
    channels: {_StoreChannel.preferences},
  );
  Future<void> setHistoryTab(bool value) =>
      _setting('historyTab', value, channels: {_StoreChannel.layout});
  Future<void> setExploreBanner(bool value) =>
      _setting('exploreBanner', value, channels: {_StoreChannel.layout});
  Future<void> setPhoneListLayout(PhoneListLayout value) =>
      _setting('phoneListLayout', value.name, channels: {_StoreChannel.layout});
  Future<void> setPureBlack(bool value) =>
      _setting('pureBlack', value, channels: {_StoreChannel.appearance});
  Future<void> setLargeTextMode(bool value) =>
      _setting('largeTextMode', value, channels: {_StoreChannel.appearance});
  Future<void> setGlassEffectMode(String mode) =>
      _glassEffectModes.contains(mode)
      ? _queue(() async {
          await preferences.setString('glassEffectMode', mode);
          _notify({_StoreChannel.appearance});
        })
      : Future.value();
  Future<void> setTranslateContent(bool value) =>
      _setting('translateContent', value, channels: {_StoreChannel.appearance});
  Future<void> setBlurCoversButton(bool value) =>
      _setting('blurCoversButton', value, channels: {_StoreChannel.appearance});
  Future<void> setBlurCoversLaunch(String value) =>
      coverBlurLaunchModes.containsKey(value)
      ? _setting(
          'blurCoversLaunch',
          value,
          channels: {_StoreChannel.appearance},
        )
      : Future.value();
  Future<void> setBlurAllCovers(bool value) =>
      _setting('blurAllCovers', value, channels: {_StoreChannel.appearance});
  Future<void> setAutoExport(bool value) => _setting(
    'exportAfterDownload',
    value,
    channels: {_StoreChannel.preferences},
  );
  Future<void> setDeleteAfterAutoExport(bool value) => _setting(
    'deleteAfterAutoExport',
    value,
    channels: {_StoreChannel.preferences},
  );
  Future<void> setDeleteAfterManualExport(bool value) => _setting(
    'deleteAfterManualExport',
    value,
    channels: {_StoreChannel.preferences},
  );
  Future<void> setAcceptedTerms(int version) =>
      _setting('acceptedTerms', version, channels: {_StoreChannel.session});
  Future<void> setPlaybackPreferences(PlaybackPreferences value) {
    PlaybackPreferences.fromJson(value.toJson());
    return _userSetting(
      'playback',
      value.toJson(),
      channels: {_StoreChannel.preferences},
    );
  }

  Future<void> setEpisodeSkipRule(
    String key,
    SkipRule rule, {
    required String source,
    bool keepEmpty = false,
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (isIncognito(source)) return;
      final playback = playbackPreferences;
      final rules = {...playback.skipRules};
      if (rule.isEmpty && !keepEmpty) {
        rules.remove(key);
      } else {
        rules[key] = rule;
      }
      final settings = {
        ..._userSettings,
        'playback': playback.copyWith(skipRules: rules).toJson(),
      };
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify({_StoreChannel.preferences});
      _notifySync(immediate: true);
    });
  }

  Future<void> setDownloadPreferences(DownloadPreferences value) {
    final normalized = DownloadPreferences.fromJson(value.toJson());
    return _userSetting(
      'downloadPreferences',
      normalized.toJson(),
      channels: {_StoreChannel.preferences},
    );
  }

  Future<void> _persistLibrary(
    String profileId, {
    List<WatchEntry>? history,
    bool clear = false,
    _FavoriteChanges? favorites,
    Map<String, Drama>? entries,
    Map<String, FollowState>? states,
    SyncMeta? meta,
  }) => _persist(() async {
    if (history == null && favorites == null && meta == null) return;
    final historyName = _userFile(profileId, 'history');
    final favoritesName = _userFile(profileId, 'favorites');
    if (_persistence case IncrementalStorePersistence incremental) {
      final rows = history == null ? null : _historyDelta(history, clear);
      final FavoritesDelta? follows = favorites == null
          ? null
          : (
              upsertDramas: [
                for (final drama in favorites.dramas.values) drama.toJson(),
              ],
              upsertStates: {
                for (final entry in favorites.states.entries)
                  entry.key: entry.value.toJson(),
              },
              deleteIds: favorites.deleted,
            );
      if (meta != null || (rows != null && follows != null)) {
        await incremental.patchLibrary(
          'users/$profileId',
          history: rows,
          favorites: follows,
          syncMeta: meta?.toJson(),
        );
      } else if (rows != null) {
        await incremental.patchHistory(
          historyName,
          upsert: rows.upsert,
          deleteIds: rows.deleteIds,
          clear: rows.clear,
          maxEntries: rows.maxEntries,
        );
      } else if (follows != null) {
        await incremental.patchFavorites(
          favoritesName,
          upsertDramas: follows.upsertDramas,
          upsertStates: follows.upsertStates,
          deleteIds: follows.deleteIds,
        );
      }
      return;
    }
    final writes = <String, Object?>{
      if (history != null)
        historyName: [for (final row in history) row.toJson()],
    };
    if (favorites != null) {
      final nextEntries = Map.of(entries ?? _favorites);
      final nextStates = Map.of(states ?? _followStates);
      favorites.applyTo(nextEntries, nextStates);
      writes[favoritesName] = {
        'favorites': [for (final drama in nextEntries.values) drama.toJson()],
        'followStates': {
          for (final entry in nextStates.entries)
            entry.key: entry.value.toJson(),
        },
      };
    }
    if (meta != null) writes[_userFile(profileId, 'syncMeta')] = meta.toJson();
    if (writes.length == 1) {
      await _persistence.write(writes.keys.single, writes.values.single);
    } else if (_persistence case LocalFiles files) {
      await files.writeBatch(writes);
    } else {
      final original = await _persistence.dump();
      await _persistence.replaceAll({
        for (final file in original.entries) file.key: jsonDecode(file.value),
        ...writes,
      });
    }
  });

  List<WatchEntry> _updatedHistory(Map<String, WatchEntry> changes) =>
      _orderedHistory([
        ...changes.values,
        for (final entry in _history.entries)
          if (!changes.containsKey(entry.key)) entry.value,
      ]).take(webDavMaxHistory).toList(growable: false);

  HistoryDelta _historyDelta(List<WatchEntry> rows, bool clear) {
    final deleted =
        clear ? <String>{} : {..._pendingQuietHistoryIds, ..._history.keys}
          ..removeAll(rows.map((row) => row.drama.id));
    return (
      upsert: [
        for (final row in rows.reversed)
          if (_pendingQuietHistoryIds.contains(row.drama.id) ||
              !identical(_history[row.drama.id], row))
            row.toJson(),
      ],
      deleteIds: deleted,
      clear: clear,
      maxEntries: webDavMaxHistory,
    );
  }

  void _cancelQuietHistory() {
    _quietHistoryTimer?.cancel();
    _quietHistoryTimer = null;
    _pendingQuietHistoryIds.clear();
    _quietHistoryDelaySeconds = 1;
  }

  void _scheduleQuietHistory(Map<String, WatchEntry> next) {
    for (final entry in next.entries) {
      if (!identical(entry.value, _history[entry.key])) {
        _pendingQuietHistoryIds.add(entry.key);
      }
    }
    _pendingQuietHistoryIds.addAll(
      _history.keys.where((id) => !next.containsKey(id)),
    );
    _armQuietHistory();
  }

  void _armQuietHistory() {
    if (_disposed ||
        _erased ||
        _configurationError != null ||
        _pendingQuietHistoryIds.isEmpty ||
        _quietHistoryTimer != null) {
      return;
    }
    final owner = _current;
    _quietHistoryTimer = Timer(
      Duration(seconds: _quietHistoryDelaySeconds),
      () {
        final timer = _quietHistoryTimer;
        unawaited(
          _queue(() async {
            if (!_disposed &&
                owner == _current &&
                identical(timer, _quietHistoryTimer)) {
              await _flushQuietHistory();
            }
          }).catchError((Object _) {}),
        );
      },
    );
  }

  Future<void> _saveLibrary({
    _FavoriteChanges? favorites,
    List<WatchEntry>? history,
    bool clearHistory = false,
    bool quiet = false,
    SyncMeta? meta,
  }) async {
    final changes = favorites == null || favorites.isEmpty ? null : favorites;
    final deferHistory = quiet && changes == null && meta == null;
    final pruned = meta == null ? null : _pruneSyncMeta(meta, changes);
    if (!deferHistory) {
      await _persistLibrary(
        _current,
        history: history,
        clear: clearHistory,
        favorites: changes,
        meta: pruned,
      );
    }
    if (pruned != null) _syncMeta = pruned;
    if (favorites != null && !favorites.isEmpty) {
      favorites.applyTo(_favorites, _followStates);
      _favoritesCache = null;
    }
    if (history != null) {
      final next = {for (final row in history) row.drama.id: row};
      if (deferHistory) {
        _scheduleQuietHistory(next);
      } else {
        _cancelQuietHistory();
      }
      _history = next;
      _historyCache = null;
    }
  }

  Set<String> get _activeSearchKeys => {
    for (final entry in recentSearches)
      if (entry.trim().isNotEmpty) recentSearchKey(entry),
  };

  SyncMeta _pruneSyncMeta(SyncMeta meta, _FavoriteChanges? changes) {
    final active = _favorites.keys.toSet();
    if (changes != null) {
      active
        ..removeAll(changes.deleted)
        ..addAll(changes.dramas.keys);
    }
    return meta.prune(
      activeFavoriteIds: active,
      activeSearchKeys: _activeSearchKeys,
    );
  }

  Future<void> _saveSyncMeta(SyncMeta meta) async {
    final pruned = _pruneSyncMeta(meta, null);
    await _write(_userFile(_current, 'syncMeta'), pruned.toJson());
    _syncMeta = pruned;
  }

  Future<void> toggleFavorite(Drama drama) => _changeFavorite(drama);

  Future<void> setFavorite(Drama drama, {required bool following}) =>
      _changeFavorite(drama, following: following);

  Future<void> restoreFavorite(Drama drama, FollowState? state) =>
      _changeFavorite(drama, following: true, restoredState: state);

  Future<void> _changeFavorite(
    Drama drama, {
    bool? following,
    FollowState? restoredState,
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(drama.source) || epoch != _epoch) return;
      final exists = _favorites.containsKey(drama.id);
      final next = following ?? !exists;
      if (exists == next) return;
      final changes = _FavoriteChanges();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt);
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      if (!next) {
        changes.deleted.add(drama.id);
        favUpdated.remove(drama.id);
        favDeleted[drama.id] = nowMs;
      } else {
        if (_favorites.length >= 20000) throw StateError(tr('追剧数量已达上限，请先整理追剧'));
        changes.follow(drama, _followStates);
        if (restoredState != null) changes.states[drama.id] = restoredState;
        favUpdated[drama.id] = nowMs;
        favDeleted.remove(drama.id);
      }
      await _saveLibrary(
        favorites: changes,
        meta: _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify({_StoreChannel.follow});
      _notifySync(immediate: true);
    });
  }

  Future<Set<String>> profilesFollowing(String dramaId) async {
    await _writes.catchError((Object _) {});
    _requireAdmin();
    final followed = <String>{};
    for (final profile in _profiles) {
      if (profile.admin) continue;
      for (final row in _rows((await _readFavorites(profile.id)).favorites)) {
        try {
          if (Drama.fromJson(row).id == dramaId) {
            followed.add(profile.id);
            break;
          }
        } catch (_) {}
      }
    }
    return followed;
  }

  Future<void> setFavoriteForProfile(
    String profileId,
    Drama drama, {
    required bool following,
  }) => _queue(() async {
    _requireAdmin();
    final target = _profiles
        .where((profile) => !profile.admin && profile.id == profileId)
        .firstOrNull;
    if (target == null) throw StateError(tr('用户不存在'));
    if (following &&
        (!SourceSite.isAvailable(drama.source) ||
            !sourceEnabled(drama.source) ||
            !target.allows(drama.source))) {
      throw StateError(tr('该用户未开放此站源'));
    }
    final collection = await _readFavorites(target.id);
    final entries = <String, Drama>{};
    for (final row in _rows(collection.favorites)) {
      try {
        final item = Drama.fromJson(row);
        entries[item.id] = item;
      } catch (_) {}
    }
    final rawStates = collection.states;
    final states = <String, FollowState>{};
    for (final item in entries.values) {
      try {
        states[item.id] = FollowState.fromJson(
          Map<String, dynamic>.from(rawStates[item.id] as Map),
        );
      } catch (_) {
        states[item.id] = FollowState.initial(item);
      }
    }
    SyncMeta meta;
    try {
      meta = SyncMeta.fromJson(
        await _readFile(_userFile(target.id, 'syncMeta')),
      );
    } catch (_) {
      meta = const SyncMeta();
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final favUpdated = Map<String, int>.of(meta.favoriteUpdatedAt);
    final favDeleted = Map<String, int>.of(meta.favoriteDeletedAt);
    final changes = _FavoriteChanges();
    final active = entries.keys.toSet();
    if (following) {
      if (!entries.containsKey(drama.id) && entries.length >= 20000) {
        throw StateError(tr('追剧数量已达上限，请先整理追剧'));
      }
      changes.follow(drama, states);
      active.add(drama.id);
      favUpdated[drama.id] = nowMs;
      favDeleted.remove(drama.id);
    } else {
      changes.deleted.add(drama.id);
      active.remove(drama.id);
      favUpdated.remove(drama.id);
      favDeleted[drama.id] = nowMs;
    }
    final pruned = meta
        .copyWith(favoriteUpdatedAt: favUpdated, favoriteDeletedAt: favDeleted)
        .prune(activeFavoriteIds: active);
    await _persistLibrary(
      target.id,
      favorites: changes,
      entries: entries,
      states: states,
      meta: pruned,
    );
  });

  Future<void> removeFavorites(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_favorites[id] case final drama? when allowsSource(drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt)
        ..removeWhere((id, _) => removed.contains(id));
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      for (final id in removed) {
        favDeleted[id] = nowMs;
      }
      await _saveLibrary(
        favorites: _FavoriteChanges()..deleted.addAll(removed),
        meta: _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify({_StoreChannel.follow});
      _notifySync(immediate: true);
    });
  }

  Future<void> markUpdatesRead(String id) => markUpdatesReadBatch([id]);

  Future<void> markUpdatesReadBatch(Iterable<String> ids) {
    final epoch = _epoch;
    final targets = ids.toSet();
    return _queue(() async {
      if (locked || epoch != _epoch || targets.isEmpty) return;
      final changes = _FavoriteChanges();
      for (final id in targets) {
        if (!isFavorite(id)) continue;
        final favorite = _favorites[id];
        final current = _followStates[id];
        if (favorite == null ||
            current == null ||
            isIncognito(favorite.source)) {
          continue;
        }
        final marked = current.markRead();
        if (!_sameFollowState(marked, current)) {
          changes.states[id] = marked;
        }
      }
      if (changes.isEmpty) return;
      await _saveLibrary(favorites: changes);
      _notify({_StoreChannel.follow});
      _notifySync(immediate: true);
    });
  }

  Future<void> observeFollowSeasons(
    String id,
    List<DramaSeason> seasons, {
    bool? baseline,
  }) => observeFollowSeasonsBatch({id: seasons}, baseline: baseline);

  Future<void> observeFollowSeasonsBatch(
    Map<String, List<DramaSeason>> batches, {
    bool? baseline,
  }) {
    final epoch = _epoch;
    final copied = Map<String, List<DramaSeason>>.of(batches);
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final expanded = Map<String, List<DramaSeason>>.of(copied);
      for (final list in copied.values) {
        if (list.length < 2) continue;
        for (final season in list) {
          final id = season.drama.id;
          if (_favorites.containsKey(id) && !expanded.containsKey(id)) {
            expanded[id] = list;
          }
        }
      }
      final changes = _FavoriteChanges();
      final favoriteIds = _favorites.keys.toSet();
      final watchedIds = _history.keys.toSet();
      for (final entry in expanded.entries) {
        final favorite = _favorites[entry.key];
        final current = _followStates[entry.key];
        if (favorite == null ||
            current == null ||
            !allowsSource(favorite.source) ||
            isIncognito(favorite.source)) {
          continue;
        }
        final updated = current.observeSeasons(
          anchorId: entry.key,
          seasons: entry.value,
          favoriteIds: favoriteIds,
          watchedIds: watchedIds,
          baseline: baseline,
        );
        if (!identical(updated, current)) {
          changes.states[entry.key] = updated;
        }
      }
      if (changes.isEmpty) return;
      await _saveLibrary(favorites: changes);
      _notify({_StoreChannel.follow});
      _notifySync(immediate: false);
    });
  }

  Future<void> saveWatch(WatchEntry entry, {bool quiet = false}) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsPlaybackSource(entry.drama.source) ||
          isIncognito(entry.drama.source) ||
          epoch != _epoch) {
        return;
      }
      final id = entry.drama.id;
      final latest = _history.values.firstOrNull;
      final previous = _history[id]?.drama;
      final current = previous == null
          ? entry
          : WatchEntry(
              drama: previous.merge(entry.drama),
              episode: entry.episode,
              position: entry.position,
              duration: entry.duration,
              updatedAt: entry.updatedAt,
            );
      SyncMeta? meta;
      if (_syncMeta.historyDeletedAt.containsKey(id)) {
        final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt)
          ..remove(id);
        meta = _syncMeta.copyWith(historyDeletedAt: historyDeleted);
      }
      final changes = _FavoriteChanges();
      if (_followStates[id] case final following?) {
        final state = following.observe(current.drama);
        if (!_sameFollowState(state, following)) changes.states[id] = state;
        final favorite = _favorites[id]!;
        final merged = favorite.merge(current.drama);
        if (!_sameDrama(merged, favorite)) changes.dramas[id] = merged;
      }
      for (final item in _followStates.entries) {
        if (item.key == id) continue;
        final marked = item.value.markSeriesSeasonRead(id);
        if (!identical(marked, item.value)) changes.states[item.key] = marked;
      }
      final followChanged = !changes.isEmpty;
      await _saveLibrary(
        history: _updatedHistory({id: current}),
        quiet: quiet,
        favorites: changes,
        meta: meta,
      );
      if (!quiet ||
          followChanged ||
          latest == null ||
          latest.drama.id != id ||
          latest.episode != current.episode ||
          !_sameDrama(latest.drama, current.drama)) {
        final channels = <_StoreChannel>{_StoreChannel.history};
        if (followChanged) channels.add(_StoreChannel.follow);
        _notify(channels);
      }
      _notifySync(immediate: !quiet);
    });
  }

  Future<void> flushPendingWrites() => _queue(() async {
    await _flushQuietHistory();
    await _flushChannelReadCursors();
  });

  Future<void> _flushQuietHistory() async {
    _quietHistoryTimer?.cancel();
    _quietHistoryTimer = null;
    if (_pendingQuietHistoryIds.isNotEmpty && !_erased) {
      try {
        await _persistLibrary(
          _current,
          history: _history.values.toList(growable: false),
        );
      } catch (_) {
        _quietHistoryDelaySeconds = (_quietHistoryDelaySeconds * 2).clamp(
          2,
          60,
        );
        _armQuietHistory();
        rethrow;
      }
    }
    _cancelQuietHistory();
  }

  Future<void> clearHistory() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      var maxExisting = _syncMeta.historyClearedAt;
      for (final entry in _history.values) {
        final ms = entry.updatedAt.millisecondsSinceEpoch;
        if (ms > maxExisting) maxExisting = ms;
      }
      for (final ms in _syncMeta.historyDeletedAt.values) {
        if (ms > maxExisting) maxExisting = ms;
      }
      final clearedAt = nowMs > maxExisting ? nowMs : maxExisting + 1;
      await _saveLibrary(
        history: const [],
        clearHistory: true,
        meta: _syncMeta.copyWith(
          historyClearedAt: clearedAt,
          historyDeletedAt: const {},
        ),
      );
      _notify({_StoreChannel.history});
      _notifySync(immediate: true);
    });
  }

  Future<void> removeHistory(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_history[id] case final entry?
              when allowsSource(entry.drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt);
      for (final id in removed) {
        historyDeleted[id] = nowMs;
      }
      await _saveLibrary(
        history: [
          for (final entry in _history.values)
            if (!removed.contains(entry.drama.id)) entry,
        ],
        meta: _syncMeta.copyWith(historyDeletedAt: historyDeleted),
      );
      _notify({_StoreChannel.history});
      _notifySync(immediate: true);
    });
  }

  Future<void> refreshDrama(Drama drama) => refreshDramas([drama]);

  Future<void> refreshDramas(Iterable<Drama> dramas) {
    final epoch = _epoch;
    final updates = dramas.toList();
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final changes = _FavoriteChanges();
      final history = <String, WatchEntry>{};
      for (final drama in updates) {
        if (!allowsSource(drama.source) || isIncognito(drama.source)) continue;
        final id = drama.id;
        final favorite = changes.dramas[id] ?? _favorites[id];
        if (favorite != null) {
          final merged = favorite.merge(drama);
          if (!_sameDrama(merged, favorite)) changes.dramas[id] = merged;
          final previousState = changes.states[id] ?? _followStates[id]!;
          final nextState = previousState.observe(merged);
          if (!_sameFollowState(nextState, previousState)) {
            changes.states[id] = nextState;
          }
        }
        final watched = history[id] ?? _history[id];
        if (watched != null) {
          final merged = watched.drama.merge(drama);
          if (!_sameDrama(merged, watched.drama)) {
            history[id] = WatchEntry(
              drama: merged,
              episode: watched.episode,
              position: watched.position,
              duration: watched.duration,
              updatedAt: watched.updatedAt,
            );
          }
        }
      }
      if (changes.isEmpty && history.isEmpty) return;
      await _saveLibrary(
        favorites: changes,
        history: history.isEmpty ? null : _updatedHistory(history),
      );
      final channels = <_StoreChannel>{
        if (history.isNotEmpty) _StoreChannel.history,
        if (!changes.isEmpty) _StoreChannel.follow,
      };
      _notify(channels);
      _notifySync(immediate: false);
    });
  }

  Future<SyncSnapshot> exportSyncSnapshot() async {
    await _writes.catchError((Object _) {});
    if (locked) throw StateError(tr('当前用户已锁定，无法同步'));
    return SyncSnapshot(
      history: _history.values.toList(),
      favorites: _favorites.values.toList(),
      followStates: Map<String, FollowState>.of(_followStates),
      recentSearches: recentSearches,
      meta: _syncMeta,
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> applySyncSnapshot(
    SyncSnapshot snapshot, {
    required int epoch,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch) return;
      final favorites = {
        for (final drama in snapshot.favorites) drama.id: drama,
      };
      final states = <String, FollowState>{
        for (final drama in snapshot.favorites)
          drama.id:
              snapshot.followStates[drama.id] ?? FollowState.initial(drama),
      };
      final history = _orderedHistory(snapshot.history);
      final searches = snapshot.recentSearches
          .take(webDavMaxRecentSearches)
          .toList();
      final activeSearchKeys = {
        for (final entry in searches)
          if (entry.trim().isNotEmpty) recentSearchKey(entry),
      };
      final prunedMeta = snapshot.meta.prune(
        activeFavoriteIds: favorites.keys.toSet(),
        activeSearchKeys: activeSearchKeys,
      );
      final nextUserSettings = {..._userSettings, 'recentSearches': searches};
      await _write(_userFile(_current, 'favorites'), {
        'favorites': [for (final drama in favorites.values) drama.toJson()],
        'followStates': {
          for (final entry in states.entries) entry.key: entry.value.toJson(),
        },
      });
      await _write(_userFile(_current, 'history'), [
        for (final entry in history.take(webDavMaxHistory)) entry.toJson(),
      ]);
      await _write(_userFile(_current, 'settings'), nextUserSettings);
      await _write(_userFile(_current, 'syncMeta'), prunedMeta.toJson());
      _cancelQuietHistory();
      _followStates
        ..clear()
        ..addAll(states);
      _favorites
        ..clear()
        ..addAll(favorites);
      _historyCache = null;
      _history
        ..clear()
        ..addEntries(
          history
              .take(webDavMaxHistory)
              .map((entry) => MapEntry(entry.drama.id, entry)),
        );
      _userSettings = nextUserSettings;
      _syncMeta = prunedMeta;
      _favoritesCache = null;
      applied = true;
      _notify({
        _StoreChannel.history,
        _StoreChannel.follow,
        _StoreChannel.search,
      });
    });
    return applied;
  }

  void _requireAdmin() {
    if (locked || !profile.admin) throw StateError(tr('仅管理员可以修改此设置'));
  }

  Future<void> _checkPin(LocalProfile target, String pin) async {
    if (DateTime.now().isBefore(_retryAfter)) {
      throw StateError(tr('密码输入过于频繁，请稍后再试'));
    }
    if (!await checkProfilePin(target, pin)) {
      _failures++;
      if (_failures >= 3) {
        _retryAfter = DateTime.now().add(
          Duration(seconds: (_failures * 2).clamp(0, 30)),
        );
      }
      throw StateError(tr('密码不正确'));
    }
    _failures = 0;
  }

  Future<void> _saveUsers(
    List<LocalProfile> profiles,
    String active,
    bool? forceLogin,
  ) => _write(_usersFile, {
    'profiles': [for (final profile in profiles) profile.toJson()],
    'active': active,
    'forceLogin': ?forceLogin,
  });

  Future<void> switchProfile(String id, {String pin = ''}) => _queue(() async {
    if (_configurationError != null) throw StateError(_configurationError!);
    final target = _profiles.firstWhere((profile) => profile.id == id);
    await _checkPin(target, pin);
    await _flushQuietHistory();
    await _flushChannelReadCursors();
    final user = await _readUser(id);
    await _saveUsers(_profiles, id, _forceLogin);
    _current = id;
    _locked = false;
    _commitUser(user);
    _epoch++;
    _notify({
      _StoreChannel.session,
      _StoreChannel.history,
      _StoreChannel.follow,
      _StoreChannel.search,
      _StoreChannel.source,
      _StoreChannel.preferences,
    });
  });
  void lock() {
    lockChannelVault();
    if (!profile.protected) return;
    _locked = true;
    _incognitoSource = null;
    _lastNonAdultSource = null;
    _epoch++;
    _notify({
      _StoreChannel.session,
      _StoreChannel.history,
      _StoreChannel.follow,
      _StoreChannel.search,
      _StoreChannel.source,
      _StoreChannel.preferences,
    });
  }

  Future<void> saveProfile({
    String? id,
    required String name,
    required List<String> sources,
    required bool download,
    bool browse = true,
    String? pin,
  }) => _queue(() async {
    _requireAdmin();
    final old = _profiles.where((profile) => profile.id == id).firstOrNull;
    final targetId = old?.id ?? randomProfileToken();
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 40) {
      throw StateError(tr('用户名需要 1 至 40 个字符'));
    }
    if (sources.any((source) => !validSourceId(source))) {
      throw StateError(tr('站源无效'));
    }
    if (old == null && _profiles.length >= 20) {
      throw StateError(tr('最多支持 20 个本地用户'));
    }
    var salt = old?.salt ?? '', hash = old?.pinHash ?? '';
    if (pin != null) {
      if (pin.isEmpty) {
        salt = '';
        hash = '';
      } else {
        if (pin.length < 6 || pin.length > 128) {
          throw StateError(tr('密码需要 6 至 128 个字符'));
        }
        salt = randomProfileToken();
        hash = await _pinHasher(pin, salt);
      }
    }
    _requireAdmin();
    final updated = LocalProfile(
      id: targetId,
      name: cleanName,
      admin: targetId == 'default',
      sources: sources.toSet().toList(),
      download: download,
      browse: targetId == 'default' ? true : browse,
      salt: salt,
      pinHash: hash,
    );
    final profiles =
        [
          for (final profile in _profiles)
            if (profile.id != targetId) profile,
          updated,
        ]..sort(
          (a, b) => a.admin
              ? -1
              : b.admin
              ? 1
              : a.name.compareTo(b.name),
        );
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    _notify({
      _StoreChannel.session,
      if (targetId == _current) ...{
        _StoreChannel.history,
        _StoreChannel.follow,
        _StoreChannel.source,
      },
    });
  });
  Future<void> deleteProfile(String id) => _queue(() async {
    _requireAdmin();
    if (id == 'default') throw StateError(tr('不能删除管理员'));
    final profiles = _profiles.where((profile) => profile.id != id).toList();
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    await _persistence.remove('users/$id').catchError((Object _) {});
    _notify({_StoreChannel.session});
  });

  Future<String> exportBackup({Iterable<String> modules = const []}) async {
    await flushPendingWrites();
    _requireAdmin();
    final epoch = _epoch;
    if (_hasVaultData(_telegram) && !channelVaultUnlocked) {
      throw StateError(tr('请先解锁私密区'));
    }
    final libraries = <String, Object?>{};
    for (final profile in _profiles) {
      Future<Object?> read(String name) =>
          _readFile(_userFile(profile.id, name));
      final settings = _map(await read('settings'));
      var channels = const TelegramStore().toJson(includeVaultLock: false);
      try {
        final stored = await read('channels');
        if (stored != null) {
          channels = TelegramStore.fromJson(
            Map<String, dynamic>.from(stored as Map),
          ).toJson(includeVaultLock: false);
        }
      } catch (error) {
        DiaryService.add('[存储] ${profile.id} 的频道配置无法备份：$error');
      }
      final collection = await _readFavorites(profile.id);
      final favorites = collection.favorites;
      final ids = {
        for (final row in favorites)
          if (row is Map) row['id'],
      };
      libraries[profile.id] = {
        'channels': channels,
        'history': _list(await read('history')),
        'favorites': favorites,
        'followStates': collection.states
          ..removeWhere((id, _) => !ids.contains(id)),
        'source': settings['source'] is String ? settings['source'] : '',
        if (settings['incognitoBrowse'] case final String mode
            when incognitoBrowseModes.containsKey(mode))
          'incognitoBrowse': mode,
        'playback': _map(settings['playback']),
        'downloadPreferences': _map(settings['downloadPreferences']),
        'recentSearches': _list(settings['recentSearches']),
      };
    }
    final repositories = hasPendingModuleRepositories
        ? readModuleRepositoryBackup(_settings[_pendingRepositories])
        : await _moduleBackup?.load();
    _requireAdmin();
    if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
    if (_hasVaultData(_telegram) && !channelVaultUnlocked) {
      throw StateError(tr('请先解锁私密区'));
    }
    final content = jsonEncode({
      'schema': 1,
      'app': 'zhenguojian',
      'profiles': _profiles.map((profile) => profile.toJson()).toList(),
      for (final key in _backupFlagDefaults.keys) key: _backupFlag(key),
      'displayMode': displayMode,
      'themeMode': themeMode,
      'language': language,
      'themeColor': themeColor.name,
      'phoneListLayout': phoneListLayout.name,
      'blurCoversLaunch': blurCoversLaunch,
      'forceLogin': forceLogin,
      'sourceSwitches': _limitSourceSwitches(_sourceSwitches),
      'sourceOrder': sourceOrder,
      'pinnedSources': pinnedSources.toList(),
      'sourceGroups': _sourceGroups,
      'modules': _limitedSourceIds(modules).toList(),
      if (repositories != null)
        'moduleRepositories': [for (final repo in repositories) repo.toJson()]
      else if (_settings['moduleRepositories'] case final List stored)
        'moduleRepositories': stored,
      'libraries': libraries,
    });
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw StateError(tr('备份超过 8 MiB 保存上限，请先整理记录；尚未写出备份文件'));
    }
    validateBackup(content);
    return content;
  }

  Map<String, dynamic> validateBackup(String content) {
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw FormatException(tr('备份文件过大'));
    }
    final data = jsonDecode(content) as Map<String, dynamic>;
    if (data['schema'] != 1 || data['app'] != 'zhenguojian') {
      throw FormatException(tr('不支持的备份格式'));
    }
    data.removeWhere((key, _) => _retiredKeys.contains(key));
    final profiles = _readProfiles(data['profiles']);
    if (data.containsKey('themeMode') &&
        !_themeModes.contains(data['themeMode'])) {
      throw FormatException(tr('备份主题设置无效'));
    }
    if (data.containsKey('language') &&
        !_languages.contains(data['language'])) {
      throw FormatException(tr('备份语言设置无效'));
    }
    if (data.containsKey('followSystemColor') &&
            data['followSystemColor'] is! bool ||
        data.containsKey('themeColor') &&
            ThemeColor.byName(data['themeColor']) == null) {
      throw FormatException(tr('备份主题色设置无效'));
    }
    if (data.containsKey('blurCoversLaunch') &&
        !coverBlurLaunchModes.containsKey(data['blurCoversLaunch'])) {
      throw FormatException(tr('备份封面模糊设置无效'));
    }
    if (data.containsKey('forceLogin') && data['forceLogin'] is! bool) {
      throw FormatException(tr('备份登录设置无效'));
    }
    if (data.containsKey('phoneListLayout') &&
        !_phoneListLayouts.containsKey(data['phoneListLayout'])) {
      throw FormatException(tr('备份设置无效'));
    }
    if ({
      ..._backupFlagDefaults.keys,
      'blurCoversOnLaunch',
    }.any((key) => data.containsKey(key) && data[key] is! bool)) {
      throw FormatException(tr('备份设置无效'));
    }
    if (data['sourceSwitches'] case final Object switches) {
      if (switches is! Map ||
          switches.length > _maxSourceSettings ||
          switches.entries.any(
            (entry) =>
                entry.key is! String ||
                !validSourceId(entry.key as String) ||
                entry.value is! bool,
          )) {
        throw FormatException(tr('备份站源设置无效'));
      }
    }
    if (data['sourceOrder'] case final Object order) {
      if (order is! List ||
          order.length > _maxSourceSettings ||
          order.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份站源顺序无效'));
      }
    }
    if (data.containsKey('pinnedSources')) {
      final pins = data['pinnedSources'];
      if (pins is! List ||
          pins.length > _maxSourceSettings ||
          pins.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份站源设置无效'));
      }
    }
    if (data.containsKey('sourceGroups')) {
      final groups = data['sourceGroups'];
      if (groups is! Map ||
          groups.length > _maxSourceSettings ||
          groups.entries.any(
            (entry) =>
                entry.key is! String ||
                !validSourceId(entry.key as String) ||
                _sourceGroupName(entry.value).isEmpty,
          )) {
        throw FormatException(tr('备份站源设置无效'));
      }
    }
    if (data.containsKey('moduleRepositories')) {
      data['moduleRepositories'] = [
        for (final repository in readModuleRepositoryBackup(
          data['moduleRepositories'],
        ))
          repository.toJson(),
      ];
    }
    if (data['modules'] case final Object modules) {
      if (modules is! List ||
          modules.length > _maxSourceSettings ||
          modules.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份模块列表无效'));
      }
    }
    final libraries = data['libraries'] as Map;
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      if (library['channels'] != null) {
        TelegramStore.fromJson(
          Map<String, dynamic>.from(library['channels'] as Map),
        );
      }
      final history = library['history'] as List,
          favorites = library['favorites'] as List;
      if (history.length > 300 || favorites.length > 20000) {
        throw FormatException(tr('备份记录过多'));
      }
      for (final row in history) {
        WatchEntry.fromJson(Map<String, dynamic>.from(row as Map));
      }
      for (final row in favorites) {
        Drama.fromJson(Map<String, dynamic>.from(row as Map));
      }
      final states = library['followStates'] as Map? ?? {};
      final favoriteIds = favorites.map((row) => (row as Map)['id']).toSet();
      if (states.length > 20000 ||
          states.keys.any((id) => id is! String || !favoriteIds.contains(id))) {
        throw FormatException(tr('备份追剧状态无效'));
      }
      for (final row in states.values) {
        FollowState.fromJson(Map<String, dynamic>.from(row as Map));
      }
      if (library['source'] is! String) {
        throw FormatException(tr('备份设置无效'));
      }
      if (library.containsKey('incognitoBrowse') &&
          !incognitoBrowseModes.containsKey(library['incognitoBrowse'])) {
        throw FormatException(tr('备份无痕浏览设置无效'));
      }
      PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(library['playback'] as Map? ?? {}),
      );
      DownloadPreferences.fromJson(
        Map<String, dynamic>.from(library['downloadPreferences'] as Map? ?? {}),
      );
      final searches = library['recentSearches'] as List? ?? [];
      if (searches.length > webDavMaxRecentSearches ||
          searches.any(
            (value) =>
                value is! String || value.runes.length > webDavMaxSearchRunes,
          )) {
        throw FormatException(tr('备份搜索记录无效'));
      }
    }
    return data;
  }

  List<String> _backupModuleIds(
    Map<String, dynamic> data,
    BackupPackages? packages,
  ) {
    final ids = (data['modules'] as List? ?? const []).cast<String>();
    if (packages != null) {
      final listed = ids.toSet();
      for (final entry in packages.modules.entries) {
        if (!listed.contains(entry.key) ||
            entry.key != entry.value.id ||
            entry.value.token.isEmpty) {
          throw FormatException(tr('备份模块列表无效'));
        }
      }
    }
    return List.unmodifiable(packages?.modules.keys ?? ids);
  }

  List<String> prepareBackupModules(
    String content, {
    BackupPackages? packages,
  }) {
    _requireAdmin();
    return _backupModuleIds(validateBackup(content), packages);
  }

  Future<void> _installBackup(
    Map<String, dynamic> data,
    BackupPackages? packages,
  ) async {
    final ids = _backupModuleIds(data, packages);
    final settings = {..._settings, 'largeTextMode': false};
    if (data['moduleRepositories'] case final List repositories) {
      settings.remove(_pendingRepositories);
      settings.remove('moduleRepositories');
      final key = _moduleBackup == null
          ? 'moduleRepositories'
          : _pendingRepositories;
      settings[key] = repositories;
    }
    final profiles = _readProfiles(data['profiles']);
    final libraries = data['libraries'] as Map;
    final contents = <String, Object?>{
      _settingsFile: {
        ...settings,
        'displayMode': _displayModes.contains(data['displayMode'])
            ? data['displayMode']
            : 'auto',
        if (data['themeMode'] case final String mode) 'themeMode': mode,
        if (data['language'] case final String language) 'language': language,
        if (ThemeColor.byName(data['themeColor']) case final color?)
          'themeColor': color.name,
        if (data['phoneListLayout'] case final String layout)
          'phoneListLayout': layout,
        for (final key in _backupFlagDefaults.keys)
          if (data[key] case final bool value) key: value,
        if (data['sourceSwitches'] case final Map switches)
          'sourceSwitches': switches,
        if (data['sourceOrder'] case final List order) 'sourceOrder': order,
        if (data['pinnedSources'] case final List pins) 'pinnedSources': pins,
        if (data['sourceGroups'] case final Map groups) 'sourceGroups': groups,
        if (data['blurCoversLaunch'] case final String mode)
          'blurCoversLaunch': mode
        else if (data['blurCoversOnLaunch'] case final bool launch)
          'blurCoversLaunch': launch ? 'all' : 'off',
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': profiles.firstWhere((profile) => profile.admin).id,
        if (data['forceLogin'] case final bool force) 'forceLogin': force,
      },
    };
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      contents.addAll({
        _userFile(profile.id, 'channels'): library['channels'] == null
            ? const TelegramStore().toJson()
            : TelegramStore.fromJson(
                Map<String, dynamic>.from(library['channels'] as Map),
              ).toJson(includeVaultLock: false),
        _userFile(profile.id, 'history'): library['history'],
        _userFile(profile.id, 'favorites'): {
          'favorites': library['favorites'],
          'followStates': library['followStates'] ?? {},
        },
        _userFile(profile.id, 'followChecks'): const {},
        _userFile(profile.id, 'settings'): {
          'source': library['source'],
          if (library['incognitoBrowse'] case final String mode
              when incognitoBrowseModes.containsKey(mode))
            'incognitoBrowse': mode,
          'playback': library['playback'] ?? {},
          'downloadPreferences': library['downloadPreferences'] ?? {},
          'recentSearches': library['recentSearches'] ?? [],
        },
      });
    }
    try {
      await _persistence.replaceAll(contents);
    } catch (_) {
      throw StateError(tr('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
    _cancelQuietHistory();
    await _removeLegacy();
    await _initialize();
    await _restoredPackages?.discard();
    _restoredPackages = ids.isEmpty ? null : packages;
    _restoredModules = ids;
    _epoch++;
    _notify({
      _StoreChannel.appearance,
      _StoreChannel.session,
      _StoreChannel.history,
      _StoreChannel.follow,
      _StoreChannel.search,
      _StoreChannel.source,
      _StoreChannel.layout,
      _StoreChannel.preferences,
    });
  }

  Future<void> importBackup(String content, {BackupPackages? packages}) =>
      _queue(() async {
        _requireAdmin();
        await _installBackup(validateBackup(content), packages);
      });

  Future<LocalProfile?> _originalAdmin() async {
    Object? records;
    try {
      final users = await _persistence.read(_usersFile);
      if (users is Map) records = users['profiles'];
    } catch (_) {}
    if (records == null) {
      try {
        final raw = preferences.getString(LocalSnapshot.storageKey);
        final values = raw == null
            ? null
            : (jsonDecode(raw) as Map)['values'] as Map;
        records = jsonDecode(
          (values?['profiles'] as String?) ??
              preferences.getString('profiles') ??
              '[]',
        );
      } catch (_) {}
    }
    for (final row in _list(records)) {
      if (row is Map && row['admin'] == true) {
        try {
          return LocalProfile.fromJson(Map<String, dynamic>.from(row));
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> recoverBackup(
    String content, {
    required String pin,
    BackupPackages? packages,
  }) => _queue(() async {
    if (_configurationError == null) throw StateError(tr('请从设置中恢复备份'));
    final data = validateBackup(content);
    final originalAdmin = await _originalAdmin();
    final backupAdmin = _readProfiles(
      data['profiles'],
    ).firstWhere((profile) => profile.admin);
    final verifier = originalAdmin?.protected == true
        ? originalAdmin!
        : backupAdmin;
    if (!verifier.protected) {
      throw StateError(tr('无法验证管理员身份，请使用包含管理员密码的备份恢复'));
    }
    await _checkPin(verifier, pin);
    await _installBackup(data, packages);
  });

  Future<String> exportRecoveryData() async {
    if (_configurationError == null) throw StateError(tr('请从设置中导出备份'));
    return jsonEncode({
      'app': 'zhenguojian',
      'recovery': true,
      'values': {
        for (final key in preferences.getKeys())
          if (LocalSnapshot.legacy(key)) key: preferences.get(key),
      },
      'files': await _persistence.dump(),
    });
  }

  Future<void> reload() => _queue(() async {
    await _flushQuietHistory();
    await _flushChannelReadCursors();
    final previousProfiles = _configurationError == null
        ? jsonEncode(_profiles)
        : null;
    final previousId = _current;
    final previousLocked = locked;
    await preferences.reload();
    await _initialize();
    if (_configurationError == null &&
        previousProfiles == jsonEncode(_profiles) &&
        previousId == _current) {
      _locked = previousLocked;
    } else {
      _epoch++;
    }
    _notify({
      _StoreChannel.appearance,
      _StoreChannel.session,
      _StoreChannel.history,
      _StoreChannel.follow,
      _StoreChannel.search,
      _StoreChannel.source,
      _StoreChannel.layout,
      _StoreChannel.preferences,
    });
  });

  Future<void> _queue(Future<void> Function() action) {
    _writes = _writes
        .catchError((Object _) {})
        .then((_) => _erased ? null : action());
    return _writes;
  }

  @override
  void dispose() {
    _telegramChanges.dispose();
    _channelReadChanges.dispose();
    _channelReadTimer?.cancel();
    _channelReadTimer = null;
    _disposed = true;
    _quietHistoryTimer?.cancel();
    _quietHistoryTimer = null;
    unawaited(flushPendingWrites().catchError((Object _) {}));
    _syncListeners.clear();
    _appearanceChanges.dispose();
    _sessionChanges.dispose();
    _historyChanges.dispose();
    _followChanges.dispose();
    _searchChanges.dispose();
    _sourceChanges.dispose();
    _layoutChanges.dispose();
    _preferenceChanges.dispose();
    super.dispose();
  }
}
