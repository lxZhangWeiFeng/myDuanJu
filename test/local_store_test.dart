import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_snapshot.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/local_store_persistence.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/theme_color.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _PatchFiles extends MemoryFiles implements IncrementalStorePersistence {
  final history =
      <
        ({
          String name,
          List<WatchEntry> rows,
          Set<String> deleted,
          bool clear,
          bool flush,
        })
      >[];
  final follows =
      <
        ({
          String name,
          List<String> dramas,
          Set<String> states,
          Set<String> deleted,
        })
      >[];
  final fullWrites = <String>[];
  final libraryWrites = <({bool history, bool favorites, bool syncMeta})>[];
  String? fail;
  int historyAttempts = 0;

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) {
    if (name.endsWith('/history.json') || name.endsWith('/favorites.json')) {
      fullWrites.add(name);
    }
    if (name.endsWith('/$fail.json')) throw const FileSystemException();
    return super.write(name, value, flush: flush);
  }

  @override
  Future<void> patchLibrary(
    String directory, {
    HistoryDelta? history,
    FavoritesDelta? favorites,
    Map<String, dynamic>? syncMeta,
  }) async {
    final before = Map.of(contents);
    libraryWrites.add((
      history: history != null,
      favorites: favorites != null,
      syncMeta: syncMeta != null,
    ));
    try {
      if (history != null) {
        await patchHistory(
          '$directory/history.json',
          upsert: history.upsert,
          deleteIds: history.deleteIds,
          clear: history.clear,
          maxEntries: history.maxEntries,
        );
      }
      if (favorites != null) {
        await patchFavorites(
          '$directory/favorites.json',
          upsertDramas: favorites.upsertDramas,
          upsertStates: favorites.upsertStates,
          deleteIds: favorites.deleteIds,
        );
      }
      if (syncMeta != null) await write('$directory/syncMeta.json', syncMeta);
    } catch (_) {
      contents
        ..clear()
        ..addAll(before);
      rethrow;
    }
  }

  @override
  Future<void> patchHistory(
    String name, {
    List<Map<String, dynamic>> upsert = const [],
    Set<String> deleteIds = const {},
    bool clear = false,
    int maxEntries = 300,
    bool flush = true,
  }) async {
    historyAttempts++;
    if (fail == 'history') throw const FileSystemException();
    final rows = upsert.map(WatchEntry.fromJson).toList();
    history.add((
      name: name,
      rows: rows,
      deleted: deleteIds,
      clear: clear,
      flush: flush,
    ));
    final existing = clear ? [] : await read(name) as List? ?? [];
    final changed = {...deleteIds, for (final row in rows) row.drama.id};
    contents[name] = jsonEncode(
      [
        ...upsert.reversed,
        for (final row in existing)
          if (!changed.contains(row['drama']['id'])) row,
      ].take(maxEntries).toList(),
    );
  }

  @override
  Future<void> patchFavorites(
    String name, {
    List<Map<String, dynamic>> upsertDramas = const [],
    Map<String, Map<String, dynamic>> upsertStates = const {},
    Set<String> deleteIds = const {},
    bool clear = false,
    bool flush = true,
  }) async {
    if (fail == 'favorites') throw const FileSystemException();
    follows.add((
      name: name,
      dramas: [for (final item in upsertDramas) item['id'] as String],
      states: upsertStates.keys.toSet(),
      deleted: deleteIds,
    ));
    final previous = clear ? null : await read(name) as Map?;
    final dramas = {
      for (final entry in previous?['favorites'] as List? ?? [])
        entry['id']: entry,
    };
    final states = Map.of(previous?['followStates'] as Map? ?? {});
    for (final id in deleteIds) {
      dramas.remove(id);
      states.remove(id);
    }
    for (final entry in upsertDramas) {
      dramas[entry['id']] = entry;
    }
    states.addAll(upsertStates);
    contents[name] = jsonEncode({
      'favorites': dramas.values.toList(),
      'followStates': states,
    });
  }
}

class _FailingFiles extends LocalFiles {
  _FailingFiles(super.root);
  String failure = '';
  String? failureFile;
  int writes = 0;
  final flushes = <bool>[];
  bool unreadable = false;

  @override
  Future<List<int>> load(File file) {
    if (unreadable) throw const FileSystemException('读取失败');
    return super.load(file);
  }

  @override
  Future<void> persist(File file, String content, {bool flush = true}) async {
    writes++;
    flushes.add(flush);
    switch (failureFile == null || file.path.contains('/$failureFile.json.')
        ? failure
        : '') {
      case 'throw':
        throw const FileSystemException('写入失败');
      case 'after':
        await super.persist(file, content, flush: flush);
        throw const FileSystemException('写入后确认失败');
    }
    return super.persist(file, content, flush: flush);
  }
}

File _file(LocalStore store, String name) =>
    File(path.join(store.files.root.path, name));

Object? _read(LocalStore store, String name) =>
    jsonDecode(_file(store, name).readAsStringSync());

Future<LocalStore> _open([Map<String, Object> initial = const {}]) =>
    openStore(initial, null, temporaryFiles());

String _snapshot(Map<String, Object> values) => jsonEncode({
  'version': 1,
  'values': {
    'profiles': jsonEncode([
      const LocalProfile(id: 'default', name: '管理员', admin: true).toJson(),
    ]),
    ...values,
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final first = drama('1', title: '旧资料');
  final second = drama('2', title: '新资料');

  test('history reflects installed source availability immediately', () async {
    final original = SourceSite.allValues;
    addTearDown(() => SourceSite.install(original));
    const source = SourceSite('history-plugin', '历史站源', '');
    final other = drama('1', source: source.id);
    SourceSite.install([...original, source]);
    final store = await _open();
    await store.saveWatch(watching(first));
    await store.saveWatch(watching(other));
    final cached = store.history;
    expect(
      cached.map((entry) => entry.drama.id),
      unorderedEquals([first.id, other.id]),
    );
    expect(store.history, same(cached));

    SourceSite.install(original);
    expect(store.history.single.drama.id, first.id);

    SourceSite.install([...original, source]);
    expect(
      store.history.map((entry) => entry.drama.id),
      unorderedEquals([first.id, other.id]),
    );
  });

  group('migration', () {
    test('a v1 snapshot and standalone settings move into files', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'favorites': jsonEncode([first.toJson()]),
          'history': jsonEncode([watching(first, episode: 3).toJson()]),
          'followStates': jsonEncode({
            first.id: {'knownEpisodes': 90, 'readEpisodes': 80},
          }),
          'playback': jsonEncode(const PlaybackPreferences(speed: 2).toJson()),
          'recentSearches': jsonEncode(['剧名']),
          'source': 'hongguo',
          'displayMode': 'pad',
          'themeMode': 'dark',
          'autoExport': true,
          'hideVip': false,
          'mediaHistory': '{}',
          'catalogView': '{}',
        }),
        'themeColor': 'teal',
        'followSystemColor': false,
        'sideBarExpanded': false,
        'followChecks.default': jsonEncode({
          first.id: [1000, 2],
        }),
        'seriesCandidates.default': '[]',
        'plugin_secret': 'not-ours',
      });
      expect(store.configurationError, isNull);
      expect(store.favorites.single.id, first.id);
      expect(store.watched(first.id)?.episode, 3);
      expect(store.following(first.id)?.newEpisodes, 10);
      expect(store.followChecks[first.id]?.failures, 2);
      expect(store.playbackPreferences.speed, 2);
      expect(store.recentSearches, ['剧名']);
      expect(store.source, 'hongguo');
      expect(store.displayMode, 'pad');
      expect(store.themeMode, 'dark');
      expect(store.themeColor, ThemeColor.teal);
      expect(store.followSystemColor, isFalse);
      expect(store.autoExport, isTrue);
      expect(store.sideBarExpanded, isFalse);

      expect(store.preferences.getKeys(), {'sideBarExpanded', 'plugin_secret'});
      final settings = await store.files.read('users/default/settings.json');
      expect(settings, isNot(contains('hideVip')));
      expect(settings, isNot(contains('catalogView')));
      expect(
        _file(store, 'users/default/mediaHistory.json').existsSync(),
        false,
      );

      final restarted = await restartStore(store);
      expect(restarted.favorites.single.id, first.id);
      expect(restarted.watched(first.id)?.episode, 3);
      expect(restarted.themeColor, ThemeColor.teal);
      expect(restarted.autoExport, isTrue);
    });

    test(
      'retired and future settings in snapshots and backups are ignored',
      () async {
        final store = await _open({
          LocalSnapshot.storageKey: _snapshot({
            'profiles': jsonEncode([
              const LocalProfile(
                id: 'default',
                name: '管理员',
                admin: true,
              ).toJson(),
            ]),
            'checkUpdates': 'not-a-bool',
            'usageAnalytics': {'enabled': true},
            'ignoredUpdateVersion': 12,
          }),
          'checkUpdates': 'not-a-bool',
          'usageAnalytics': true,
          'ignoredUpdateVersion': 12,
        });
        expect(store.configurationError, isNull);
        expect(store.preferences.getKeys(), isEmpty);
        final backup = jsonDecode(await store.exportBackup()) as Map;
        backup['checkUpdates'] = 'not-a-bool';
        backup['usageAnalytics'] = {'enabled': true};
        backup['ignoredUpdateVersion'] = 12;
        backup['futureSetting'] = {'enabled': true};
        ((backup['libraries'] as Map)['default'] as Map)['futureUserSetting'] =
            {'version': 2};
        await store.importBackup(jsonEncode(backup));
        expect(store.configurationError, isNull);
        expect(
          jsonEncode(await store.files.dump()),
          isNot(contains('usageAnalytics')),
        );
      },
    );

    test('old playback snapshots retain new danmaku defaults', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'playback': jsonEncode(
            const PlaybackPreferences(speed: 1.2).toJson(),
          ),
        }),
      });
      expect(store.playbackPreferences.danmakuDensity, 24);
      expect(store.playbackPreferences.danmakuBlockedRegexes, isEmpty);
      expect(store.playbackPreferences.danmakuServerUrl, isEmpty);
      final restarted = await restartStore(store);
      expect(restarted.playbackPreferences.danmakuTopEnabled, isTrue);
      expect(restarted.playbackPreferences.danmakuBottomEnabled, isTrue);
    });

    test('standalone auto export overrides an older snapshot value', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({'autoExport': true}),
        'autoExport': false,
      });
      expect(store.configurationError, isNull);
      expect((await restartStore(store)).autoExport, isFalse);
    });

    test('records saved before the snapshot move into files', () async {
      final store = await _open({
        'favorites': jsonEncode([first.toJson()]),
        'history': jsonEncode([watching(first, episode: 3).toJson()]),
        'themeMode': 'dark',
        'autoExport': true,
        'plugin_secret': 'not-ours',
      });
      expect(store.configurationError, isNull);
      expect(store.favorites.single.id, first.id);
      expect(store.watched(first.id)?.episode, 3);
      expect(store.themeMode, 'dark');
      expect(store.autoExport, isTrue);
      expect(store.preferences.getKeys(), {'plugin_secret'});

      await store.toggleFavorite(second);
      final restarted = await restartStore(store);
      expect(restarted.favorites.map((item) => item.id), [second.id, first.id]);
      expect(restarted.watched(first.id)?.episode, 3);
    });

    test('values written by other versions fall back to defaults', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'displayMode': 'standard',
          'themeMode': 'sepia',
          'sourceSwitches': 'not json',
          'sourceGateEnabled': false,
          'sourceGateHash': '',
        }),
        'themeColor': 'unknown',
        'miniWindow': '1,2',
      });
      expect(store.configurationError, isNull);
      expect(store.miniWindow, isNull);
      expect(store.playbackPreferences.autoPictureInPicture, isFalse);
      expect(store.displayMode, 'auto');
      expect(store.themeMode, 'system');
      expect(store.themeColor, ThemeColor.orange);
      expect(store.sourceEnabled('hongguo'), isTrue);
      expect(store.sourceEnabled('huangdou'), isTrue);
    });

    test('unknown future snapshot fields are ignored', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'favorites': jsonEncode([first.toJson()]),
          'newerFeature': {'enabled': true},
        }),
      });
      expect(store.configurationError, isNull);
      expect(store.favorites.single.id, first.id);
    });

    for (final (name, records) in [
      (
        'unreadable profiles',
        {
          'profiles': 'broken-json',
          'favorites': jsonEncode([first.toJson()]),
        },
      ),
      (
        'an invalid profile',
        {
          'profiles': jsonEncode([
            {
              'id': 'default',
              'name': '管理员',
              'admin': true,
              'sources': [],
              'salt': 'bad',
            },
          ]),
          'favorites': jsonEncode([first.toJson()]),
        },
      ),
    ]) {
      test('$name locks access and keeps the raw records', () async {
        final store = await _open(records);
        expect(store.configurationError, isNotNull);
        expect(store.locked, isTrue);
        expect(store.canDownload, isFalse);
        expect(store.favorites, isEmpty);
        expect(store.sources, isEmpty);
        await expectLater(store.switchProfile('default'), throwsStateError);
        await store.toggleFavorite(second);

        for (final entry in records.entries) {
          expect(store.preferences.get(entry.key), entry.value);
        }
        expect(await store.exportRecoveryData(), contains('旧资料'));
        expect(await store.files.exists(), isFalse);
      });
    }
  });

  group('state channels', () {
    test('mutations notify only their state channel', () async {
      final store = await _open();
      final counts = {
        for (final name in [
          'appearance',
          'session',
          'history',
          'follow',
          'search',
          'source',
          'layout',
          'preferences',
        ])
          name: 0,
      };
      void Function() count(String name) =>
          () => counts[name] = counts[name]! + 1;
      var parentNotifications = 0;
      store.addListener(() => parentNotifications++);
      final listeners = {
        'appearance': count('appearance'),
        'session': count('session'),
        'history': count('history'),
        'follow': count('follow'),
        'search': count('search'),
        'source': count('source'),
        'layout': count('layout'),
        'preferences': count('preferences'),
      };
      store.appearanceListenable.addListener(listeners['appearance']!);
      store.sessionListenable.addListener(listeners['session']!);
      store.historyListenable.addListener(listeners['history']!);
      store.followListenable.addListener(listeners['follow']!);
      store.searchListenable.addListener(listeners['search']!);
      store.sourceListenable.addListener(listeners['source']!);
      store.layoutListenable.addListener(listeners['layout']!);
      store.preferencesListenable.addListener(listeners['preferences']!);

      Future<void> expectOnly(
        Future<void> Function() action,
        String channel,
      ) async {
        final before = Map<String, int>.of(counts);
        await action();
        for (final entry in counts.entries) {
          final expected = entry.key == channel ? 1 : 0;
          expect(entry.value - before[entry.key]!, expected, reason: entry.key);
        }
      }

      await expectOnly(() => store.rememberSearch('搜索词'), 'search');
      await expectOnly(() => store.toggleFavorite(first), 'follow');
      await expectOnly(() => store.saveWatch(watching(second)), 'history');
      await expectOnly(() => store.setSideBarExpanded(false), 'layout');
      await expectOnly(() => store.setHistoryTab(false), 'layout');
      expect(counts['appearance'], 0);
      await expectOnly(() => store.setLargeTextMode(true), 'appearance');
      expect(store.largeTextMode, isTrue);
      expect(counts['session'], 0);
      expect(parentNotifications, 6);
    });

    test(
      'favorites cache follows profile and source visibility changes',
      () async {
        final store = await _open();
        await store.saveProfile(
          name: '访客',
          sources: ['hongguo'],
          download: false,
        );
        final viewer = store.profiles.firstWhere((profile) => !profile.admin);
        await store.switchProfile(viewer.id);
        await store.toggleFavorite(first);
        final viewerFavorites = store.favorites;
        expect(store.favorites, same(viewerFavorites));
        await store.rememberSearch('不应清理收藏缓存');
        expect(store.favorites, same(viewerFavorites));

        await store.switchProfile('default');
        expect(store.favorites, isEmpty);
        await store.toggleFavorite(second);
        expect(store.favorites.map((item) => item.id), [second.id]);

        await store.setSourceEnabled('hongguo', false);
        expect(store.favorites, isEmpty);
        await store.setSourceEnabled('hongguo', true);
        expect(store.favorites.map((item) => item.id), [second.id]);

        await store.switchProfile(viewer.id);
        expect(store.favorites.map((item) => item.id), [first.id]);
      },
    );
  });

  group('files', () {
    test('quarantined index stays locked across reload and restart', () async {
      final store = await _open({
        'history': jsonEncode([watching(first).toJson()]),
      });
      await store.toggleFavorite(first);
      await store.saveProfile(
        id: 'default',
        name: '管理员',
        sources: [],
        download: true,
        pin: '123456',
      );
      await store.setForceLogin(false);
      final backup = await store.exportBackup();
      expect(store.preferences.containsKey('history'), isFalse);
      final original = await store.files.dump();
      for (final name in ['users.json', 'users.json.bak']) {
        _file(store, name).writeAsStringSync('{');
      }
      final broken = await restartStore(store);
      expect(broken.locked, isTrue);
      expect(broken.configurationError, isNotNull);
      expect(_file(broken, 'users.json.corrupt').existsSync(), isTrue);
      await broken.reload();
      for (final current in [broken, await restartStore(broken)]) {
        expect(current.locked, isTrue);
        expect(current.configurationError, isNotNull);
        final files = await current.files.dump();
        expect(files.containsKey('users.json'), isFalse);
        for (final name in original.keys.where(
          (key) => key.startsWith('users/'),
        )) {
          expect(files[name], original[name]);
        }
      }
      await broken.recoverBackup(backup, pin: '123456');
      expect(broken.configurationError, isNull);
      expect(broken.locked, isFalse);
      expect(broken.history.single.drama.id, first.id);
      expect(broken.favorites.single.id, first.id);
    });

    test('native read failure cannot partially switch profiles', () async {
      final seed = await _open();
      await seed.saveProfile(name: '访客', sources: ['hongguo'], download: false);
      await seed.toggleFavorite(first);
      await seed.saveWatch(watching(first));
      final id = seed.profiles.last.id;
      final repository = NativeRepository(
        request: (body) async {
          final request = jsonDecode(body) as Map;
          final name = request['file'] as String?;
          if (name == 'users/$id/history.json') throw AppFailure('read failed');
          final data = switch (request['command']) {
            'exists' => {'exists': true},
            'read' => {'value': await seed.files.read(name!)},
            _ => fail('unexpected write: $request'),
          };
          return {'ok': true, 'data': data};
        },
      );
      final store = await LocalStore.open(
        seed.preferences,
        NativeStorePersistence(repository),
      );
      addTearDown(store.dispose);
      final epoch = store.profileEpoch;
      await expectLater(
        store.switchProfile(id),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.profile.id, 'default');
      expect(store.profileEpoch, epoch);
      expect(store.locked, isFalse);
      expect(store.favorites.single.id, first.id);
      expect(store.history.single.drama.id, first.id);
      expect((_read(seed, 'users.json') as Map)['active'], 'default');
    });

    test(
      'concurrent writes leave valid data without temporary files',
      () async {
        final files = temporaryFiles();
        await Future.wait([
          for (var index = 0; index < 20; index++)
            files.write('same.json', {'index': index}),
        ]);
        final saved = await files.read('same.json') as Map;
        expect(saved['index'], inInclusiveRange(0, 19));
        var temporaryFilesLeft = 0;
        await for (final entity in files.root.list(recursive: true)) {
          if (entity is File && entity.path.endsWith('.tmp')) {
            temporaryFilesLeft++;
          }
        }
        expect(temporaryFilesLeft, 0);
      },
    );

    test('a broken record file is set aside and the rest loads', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, position: 15));
      for (final name in ['history.json', 'history.json.bak']) {
        _file(store, 'users/default/$name').writeAsStringSync('{broken');
      }

      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNull);
      expect(restarted.history, isEmpty);
      expect(restarted.favorites.single.id, first.id);
      expect(
        _file(restarted, 'users/default/history.json.corrupt').existsSync(),
        isTrue,
      );
      expect(restarted.recoveredCorruptFiles, ['users/default/history.json']);
      expect(restarted.recoveredCorruptRecordCount, 0);
    });

    test(
      'a broken favorites file is reported without locking the store',
      () async {
        final store = await _open();
        await store.toggleFavorite(first);
        for (final name in ['favorites.json', 'favorites.json.bak']) {
          _file(store, 'users/default/$name').writeAsStringSync('{broken');
        }

        final restarted = await restartStore(store);
        expect(restarted.configurationError, isNull);
        expect(restarted.favorites, isEmpty);
        expect(restarted.recoveredCorruptFiles, [
          'users/default/favorites.json',
        ]);
        expect(
          _file(restarted, 'users/default/favorites.json.corrupt').existsSync(),
          isTrue,
        );
      },
    );

    test(
      'invalid rows are skipped and counted without locking the store',
      () async {
        final files = temporaryFiles();
        final store = await openStore(const {}, null, files);
        await files.write('users/default/history.json', [
          watching(first).toJson(),
          {'invalid': true},
          'invalid row',
        ]);

        final restarted = await restartStore(store);
        expect(restarted.configurationError, isNull);
        expect(restarted.history.single.drama.id, first.id);
        expect(restarted.recoveredCorruptFiles, isEmpty);
        expect(restarted.recoveredCorruptRecordCount, 2);
      },
    );

    test('a broken file falls back to its previous version', () async {
      final store = await _open();
      await store.saveWatch(watching(first, position: 15));
      await store.saveWatch(watching(first, position: 20));
      _file(store, 'users/default/history.json').writeAsStringSync('{broken');

      final restarted = await restartStore(store);
      expect(restarted.watched(first.id)?.position, 15);
    });

    test('records that cannot be opened are kept and load later', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await openStore(const {}, null, files);
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, position: 15));

      files.unreadable = true;
      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNotNull);
      expect(restarted.history, isEmpty);
      expect(
        _file(store, 'users/default/history.json.corrupt').existsSync(),
        isFalse,
      );

      files.unreadable = false;
      await restarted.reload();
      expect(restarted.configurationError, isNull);
      expect(restarted.watched(first.id)?.position, 15);
      expect(restarted.favorites.single.id, first.id);
    });

    test('a broken users file locks access', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      for (final name in ['users.json', 'users.json.bak']) {
        _file(store, name).writeAsStringSync('[]');
      }

      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNotNull);
      expect(restarted.favorites, isEmpty);
      expect(await restarted.exportRecoveryData(), contains('旧资料'));

      _file(store, 'users.json').writeAsStringSync(
        jsonEncode({
          'profiles': [
            const LocalProfile(
              id: 'default',
              name: '管理员',
              admin: true,
            ).toJson(),
          ],
        }),
      );
      await restarted.reload();
      expect(restarted.configurationError, isNull);
      expect(restarted.favorites.single.id, first.id);
    });

    test('an interrupted replacement keeps a complete store', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final root = store.files.root;

      Directory('${root.path}.new').createSync();
      File(
        path.join('${root.path}.new', 'users', 'default', 'history.json'),
      ).createSync(recursive: true);
      expect((await restartStore(store)).favorites.single.id, first.id);
      expect(Directory('${root.path}.new').existsSync(), isFalse);

      root.renameSync('${root.path}.old');
      expect((await restartStore(store)).favorites.single.id, first.id);
      expect(Directory('${root.path}.old').existsSync(), isFalse);
    });

    test('playback progress rewrites only the history file', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final favorites = _file(store, 'users/default/favorites.json');
      final before = favorites.lastModifiedSync();

      await store.saveWatch(watching(first, position: 15));
      await store.saveWatch(watching(first, position: 20));
      expect(favorites.lastModifiedSync(), before);
      expect(store.watched(first.id)?.position, 20);
    });
  });

  group('failed writes', () {
    Future<LocalStore> launch(_FailingFiles files) =>
        openStore({}, null, files);

    for (final failure in ['throw', 'after']) {
      test('a "$failure" failure leaves memory and disk unchanged', () async {
        final files = _FailingFiles(temporaryFiles().root);
        final store = await launch(files);
        await store.toggleFavorite(first);
        await store.saveWatch(watching(first, position: 15));

        for (final change in <Future<void> Function()>[
          () => store.toggleFavorite(second),
          () => store.clearHistory(),
          () => store.setThemeMode('light'),
          () => store.setPlaybackPreferences(
            const PlaybackPreferences(speed: 2, autoAdvance: false),
          ),
        ]) {
          files.failure = failure;
          await expectLater(change(), throwsStateError);
          files.failure = '';
          for (final current in [store, await restartStore(store)]) {
            expect(current.favorites.map((item) => item.id), [first.id]);
            expect(current.watched(first.id)?.position, 15);
            expect(current.themeMode, 'system');
            expect(current.playbackPreferences.speed, 1);
          }
        }

        await store.toggleFavorite(second);
        expect((await restartStore(store)).favorites, hasLength(2));
      });
    }

    test(
      'failed removal preserves unread episodes from legacy split files',
      () async {
        final files = _FailingFiles(temporaryFiles().root);
        final store = await launch(files);
        await files.write('users/default/favorites.json', [first.toJson()]);
        await files.write('users/default/followStates.json', {
          first.id: {'knownEpisodes': 90, 'readEpisodes': 80},
        });
        await store.reload();
        for (final remove in [
          () => store.toggleFavorite(first),
          () => store.removeFavorites({first.id}),
        ]) {
          files.failure = 'after';
          await expectLater(remove(), throwsStateError);
          files.failure = '';
          for (final current in [store, await restartStore(store)]) {
            expect(current.isFavorite(first.id), isTrue);
            expect(current.following(first.id)?.newEpisodes, 10);
          }
        }
        await store.markUpdatesRead(first.id);
        expect((await restartStore(store)).following(first.id)?.newEpisodes, 0);
        await store.removeFavorites({first.id});
        expect((await restartStore(store)).favorites, isEmpty);
      },
    );

    test(
      'failure in a later staged library file preserves disk and tombstones',
      () async {
        final files = _FailingFiles(temporaryFiles().root);
        final store = await launch(files);
        await store.toggleFavorite(first);
        await store.saveWatch(watching(first));
        final before = await store.exportSyncSnapshot();
        files.failure = 'after';
        files.failureFile = 'syncMeta';
        await expectLater(store.toggleFavorite(second), throwsStateError);
        await expectLater(store.clearHistory(), throwsStateError);
        files.failureFile = 'favorites';
        await expectLater(
          store.refreshDramas([drama('1', title: '更新', episodes: 92)]),
          throwsStateError,
        );
        files.failure = '';
        await store.reload();
        final reopened = await restartStore(store);
        for (final current in [store, reopened]) {
          expect(current.history.single.drama.episodes, 80);
          expect(current.favorites.single.id, first.id);
          expect(current.favorites.single.episodes, 80);
          expect(
            (await current.exportSyncSnapshot()).meta.toJson(),
            before.meta.toJson(),
          );
        }
        await store.toggleFavorite(first);
        await store.clearHistory();
        await store.reload();
        final meta = (await store.exportSyncSnapshot()).meta;
        expect(meta.favoriteDeletedAt, contains(first.id));
        expect(meta.historyClearedAt, greaterThan(0));
      },
    );

    test('a failed backup import keeps every old record', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await launch(files);
      await store.toggleFavorite(first);
      final old = await store.exportBackup();
      final backup = jsonDecode(old) as Map<String, dynamic>;
      ((backup['libraries'] as Map)['default'] as Map)
        ..['favorites'] = [second.toJson()]
        ..['followStates'] = {};
      final content = jsonEncode(backup);

      for (final failure in ['throw', 'after']) {
        files.failure = failure;
        await expectLater(store.importBackup(content), throwsStateError);
        files.failure = '';
        expect(await store.exportBackup(), old);
        expect(await (await restartStore(store)).exportBackup(), old);
      }

      await store.importBackup(content);
      expect((await restartStore(store)).favorites.single.id, second.id);
    });
  });

  test(
    'download preferences clamp limits and persist old-compatible defaults',
    () async {
      final store = await _open();
      expect(store.downloadPreferences.wifiOnly, isFalse);
      expect(store.downloadPreferences.hlsConcurrency, 6);
      expect(store.downloadPreferences.speedLimitKBps, 0);
      await store.setDownloadPreferences(
        const DownloadPreferences(
          wifiOnly: true,
          hlsConcurrency: 99,
          speedLimitKBps: 200000,
        ),
      );
      expect(store.downloadPreferences.wifiOnly, isTrue);
      expect(store.downloadPreferences.hlsConcurrency, 8);
      expect(store.downloadPreferences.speedLimitKBps, 102400);
      expect((await restartStore(store)).downloadPreferences.wifiOnly, isTrue);
    },
  );

  test('large text mode persists across reopen', () async {
    final files = temporaryFiles();
    final store = await openStore(const {}, null, files);
    expect(store.largeTextMode, isFalse);

    await store.setLargeTextMode(true);
    final reopened = await openStore(const {}, null, files);
    expect(reopened.largeTextMode, isTrue);

    await reopened.setLargeTextMode(false);
    expect((await openStore(const {}, null, files)).largeTextMode, isFalse);
  });

  group('backup', () {
    test(
      'episode skip rules persist and round-trip with playback settings',
      () async {
        final store = await _open();
        await store.setPlaybackPreferences(
          const PlaybackPreferences(autoSkip: true, loop: PlaybackLoop.episode),
        );
        const key = 'hongguo/show/episode-1';
        await store.setEpisodeSkipRule(
          key,
          const SkipRule(introSeconds: 20, outroSeconds: 8),
          source: 'hongguo',
        );
        final backup = await store.exportBackup();
        await store.setEpisodeSkipRule(
          key,
          const SkipRule(),
          source: 'hongguo',
        );
        expect(store.playbackPreferences.skipRules, isEmpty);
        await store.importBackup(backup);
        expect(store.playbackPreferences.autoSkip, isTrue);
        expect(store.playbackPreferences.loop, PlaybackLoop.episode);
        final oldCloudSnapshot = SyncSnapshot.decode(
          SyncSnapshot.empty().encode(),
        );
        expect(
          await store.applySyncSnapshot(
            oldCloudSnapshot,
            epoch: store.profileEpoch,
          ),
          isTrue,
        );
        expect(store.playbackPreferences.skipRules[key]?.toJson(), {
          'introSeconds': 20,
          'outroSeconds': 8,
        });
      },
    );

    test(
      'large text mode round-trips and defaults off in older backups',
      () async {
        final store = await _open();
        await store.setLargeTextMode(true);
        final backup = await store.exportBackup();
        expect((jsonDecode(backup) as Map)['largeTextMode'], isTrue);

        await store.setLargeTextMode(false);
        await store.importBackup(backup);
        expect(store.largeTextMode, isTrue);

        final legacy = jsonDecode(backup) as Map<String, dynamic>;
        legacy.remove('largeTextMode');
        await store.importBackup(jsonEncode(legacy));
        expect(store.largeTextMode, isFalse);

        legacy['largeTextMode'] = 'true';
        await expectLater(
          store.importBackup(jsonEncode(legacy)),
          throwsFormatException,
        );
      },
    );
    test('a round trip restores records and settings', () async {
      final store = await _open({'plugin_secret': 'stays-local'});
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, episode: 2, position: 11));
      await store.setThemeMode('dark');
      await store.setFollowSystemColor(false);
      await store.setThemeColor(ThemeColor.violet);
      await store.setAutoExport(true);
      expect(store.phoneListLayout, PhoneListLayout.threeColumns);
      await store.setPhoneListLayout(PhoneListLayout.cards);
      await store.setHistoryTab(false);
      final backup = await store.exportBackup();
      expect(backup, isNot(contains('stays-local')));

      await store.toggleFavorite(first);
      await store.clearHistory();
      await store.setThemeMode('light');
      await store.setFollowSystemColor(true);
      await store.setThemeColor(ThemeColor.blue);
      await store.setAutoExport(false);
      await store.setPhoneListLayout(PhoneListLayout.twoColumns);
      await store.setHistoryTab(true);
      await store.importBackup(backup);

      final restarted = await restartStore(store);
      expect(restarted.phoneListLayout, PhoneListLayout.cards);
      expect(restarted.favorites.single.id, first.id);
      expect(restarted.watched(first.id)?.position, 11);
      expect(restarted.themeMode, 'dark');
      expect(restarted.followSystemColor, isFalse);
      expect(restarted.themeColor, ThemeColor.violet);
      expect(restarted.autoExport, isTrue);
      expect(restarted.historyTab, isFalse);
      expect(restarted.preferences.getString('plugin_secret'), 'stays-local');
    });

    test('source switches survive a round trip', () async {
      installSourceFixture();
      final store = await _open();
      await store.setSourceEnabled('hongguo', false);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      expect(backup['sourceSwitches'], {'hongguo': false});

      await store.setSourceEnabled('hongguo', true);
      await store.importBackup(jsonEncode(backup));

      final restarted = await restartStore(store);
      expect(restarted.sourceEnabled('hongguo'), isFalse);
    });

    test(
      'the admin source order sorts sources and survives a round trip',
      () async {
        installSourceFixture();
        final store = await _open();
        final original = [for (final site in SourceSite.values) site.id];
        await store.setSourceOrder(['guipian', 'hongguo']);
        expect(
          [for (final site in SourceSite.values) site.id],
          [
            if (allSourcesEnabled) 'guipian',
            'hongguo',
            ...original.where((id) => id != 'guipian' && id != 'hongguo'),
          ],
        );
        await store.setSourceOrder(['hongguo']);
        expect(store.sourceOrder, ['hongguo', 'guipian']);
        final backup = jsonDecode(await store.exportBackup()) as Map;
        expect(backup['sourceOrder'], ['hongguo', 'guipian']);

        await store.setSourceOrder(['guipian']);
        await store.importBackup(jsonEncode(backup));

        final restarted = await restartStore(store);
        expect(restarted.sourceOrder, ['hongguo', 'guipian']);
        expect(SourceSite.values.take(2).map((site) => site.id), [
          'hongguo',
          if (allSourcesEnabled) 'guipian',
        ]);
      },
    );

    test('the backed up module list is offered once after a restore', () async {
      final store = await _open();
      final backup =
          jsonDecode(
                await store.exportBackup(
                  modules: const ['hongguo', '../x', 'hongguo', 'guipian'],
                ),
              )
              as Map;
      expect(backup['modules'], ['hongguo', 'guipian']);
      expect(store.takeRestoredModules(), isEmpty);

      await store.importBackup(jsonEncode(backup));

      expect(store.takeRestoredModules(), ['hongguo', 'guipian']);
      expect(store.takeRestoredModules(), isEmpty);
    });

    test('older backups without newer fields still import', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      for (final key in [
        'themeMode',
        'followSystemColor',
        'themeColor',
        'phoneListLayout',
      ]) {
        backup.remove(key);
      }
      backup['autoExport'] = true;
      final library = (backup['libraries'] as Map)['default'] as Map;
      for (final key in ['playback', 'downloadPreferences', 'recentSearches']) {
        library.remove(key);
      }
      library
        ..['hideVip'] = true
        ..['mediaHistory'] = {}
        ..['catalogView'] = {}
        ..['seriesCandidates'] = [];

      await store.toggleFavorite(first);
      await store.setThemeMode('dark');
      await store.setThemeColor(ThemeColor.rose);
      await store.setPhoneListLayout(PhoneListLayout.twoColumns);
      await store.importBackup(jsonEncode(backup));
      expect(store.phoneListLayout, PhoneListLayout.twoColumns);
      expect(store.favorites.single.id, first.id);
      expect(store.themeMode, 'dark');
      expect(store.themeColor, ThemeColor.rose);
      expect(store.autoExport, isFalse);
      expect(
        store.playbackPreferences.toJson(),
        const PlaybackPreferences().toJson(),
      );
    });

    test(
      'cover blur settings restore and older launch flags migrate',
      () async {
        final store = await _open();
        expect(store.blurCoversButton, isTrue);
        expect(store.blurCoversLaunch, 'adult');
        expect(store.blurAllCovers, isTrue);
        await store.setBlurCoversButton(false);
        await store.setBlurCoversLaunch('all');
        await store.setBlurAllCovers(false);
        await store.setExploreBanner(false);
        final backup = jsonDecode(await store.exportBackup()) as Map;

        await store.setBlurCoversButton(true);
        await store.setBlurCoversLaunch('off');
        await store.setBlurAllCovers(true);
        await store.setExploreBanner(true);
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversButton, isFalse);
        expect(store.blurCoversLaunch, 'all');
        expect(store.blurAllCovers, isFalse);
        expect(store.exploreBanner, isFalse);

        backup
          ..remove('blurCoversLaunch')
          ..['blurCoversOnLaunch'] = true;
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversLaunch, 'all');

        backup['blurCoversOnLaunch'] = false;
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversLaunch, 'off');

        backup['blurCoversLaunch'] = 'blurry';
        await expectLater(
          store.importBackup(jsonEncode(backup)),
          throwsFormatException,
        );
      },
    );

    test('device link records from older versions are ignored', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      final library = (backup['libraries'] as Map)['default'] as Map;
      expect(library, isNot(contains('followSync')));
      library['followSync'] = [
        {'id': 'broken'},
      ];

      await store.toggleFavorite(first);
      await store.importBackup(jsonEncode(backup));
      expect(store.favorites.single.id, first.id);
      expect(
        jsonEncode(await store.files.dump()),
        isNot(contains('followSync')),
      );
    });

    for (final (name, change) in <(String, void Function(Map))>[
      ('another app', (data) => data['app'] = 'other'),
      ('an unknown theme mode', (data) => data['themeMode'] = 'sepia'),
      ('an unknown theme color', (data) => data['themeColor'] = 'gold'),
      ('an unknown phone list layout', (data) => data['phoneListLayout'] = 1),
      ('a non-boolean setting', (data) => data['historyTab'] = 'yes'),
      ('a malformed module list', (data) => data['modules'] = ['../x']),
      ('a malformed source order', (data) => data['sourceOrder'] = ['../x']),
      (
        'a non-boolean source switch',
        (data) => data['sourceSwitches'] = {'hongguo': 'off'},
      ),
      (
        'a profile id with a path',
        (data) => (data['profiles'] as List).add({
          'id': '../escape',
          'name': '坏数据',
          'admin': false,
          'sources': [],
        }),
      ),
    ]) {
      test('a backup from $name is rejected before anything changes', () async {
        final store = await _open();
        await store.toggleFavorite(first);
        final old = await store.exportBackup();
        final data = jsonDecode(old) as Map;
        change(data);
        await expectLater(
          store.importBackup(jsonEncode(data)),
          throwsA(anything),
        );
        expect(await store.exportBackup(), old);
      });
    }
  });

  group('follows', () {
    test('three-state records from older versions still load', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'favorites': jsonEncode([first.toJson(), second.toJson()]),
          'followStates': jsonEncode({
            first.id: {
              'status': 'watched',
              'manuallyWatched': true,
              'knownEpisodes': 90,
              'readEpisodes': 80,
            },
            second.id: {
              'status': 'planned',
              'manuallyWatched': false,
              'knownEpisodes': 80,
              'readEpisodes': 80,
            },
          }),
          'lanRecords': '{}',
          'profile.viewer.lanSettings': '{}',
        }),
      });
      expect(store.configurationError, isNull);
      expect(store.following(first.id)?.newEpisodes, 10);
      expect(store.following(second.id)?.hasUpdates, isFalse);

      await store.markUpdatesRead(first.id);
      final dump = jsonEncode(await store.files.dump());
      expect(dump, isNot(contains('lanRecords')));
      expect(dump, isNot(contains('lanSettings')));
      final collection = _read(store, 'users/default/favorites.json') as Map;
      final states = collection['followStates'] as Map;
      expect(states[first.id], {'knownEpisodes': 90, 'readEpisodes': 90});
      expect(
        (await restartStore(store)).following(first.id)?.hasUpdates,
        isFalse,
      );
    });

    test('new episodes stay marked until read, not until watched', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      expect(store.following(first.id)?.hasUpdates, isFalse);

      await store.refreshDrama(drama('1', title: '旧资料', episodes: 86));
      expect(store.following(first.id)?.newEpisodes, 6);
      await store.saveWatch(watching(first, episode: 86));
      expect(store.following(first.id)?.newEpisodes, 6);

      await store.markUpdatesRead(first.id);
      expect(store.following(first.id)?.hasUpdates, isFalse);
      await store.refreshDrama(drama('1', title: '旧资料', episodes: 80));
      expect(store.following(first.id)?.hasUpdates, isFalse);
    });

    test('follow checks keep only followed dramas', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      await store.saveFollowChecks({
        first.id: FollowCheck(DateTime(2026, 10, 30)),
        second.id: FollowCheck(DateTime(2026, 10, 30), failures: 1),
      }, epoch: store.profileEpoch);
      final restarted = await restartStore(store);
      expect(restarted.followChecks.keys, [first.id]);
    });

    test('unfollowing skips switched-off sources and keeps them', () async {
      final store = await _open();
      final third = drama('3', title: '第三部');
      for (final item in [first, second, third]) {
        await store.toggleFavorite(item);
      }
      await store.saveWatch(watching(first));
      await store.setSourceEnabled('hongguo', false);
      await store.removeFavorites({first.id});
      await store.setSourceEnabled('hongguo', true);
      expect(store.favorites, hasLength(3));

      await store.removeFavorites({first.id, third.id, 'hongguo:missing'});
      expect(store.favorites.map((item) => item.id), [second.id]);
      expect(store.following(first.id), isNull);
      expect(store.watched(first.id), isNotNull);
      expect((await restartStore(store)).favorites.single.id, second.id);
    });
  });

  group('history', () {
    test(
      'visible history sorting is cached and invalidated on changes',
      () async {
        final store = await openStore();
        final first = WatchEntry(
          drama: drama('first'),
          episode: 1,
          position: 10,
          duration: 100,
          updatedAt: DateTime(2026, 1),
        );
        await store.saveWatch(first);
        final cached = store.history;
        expect(store.history, same(cached));

        await store.saveWatch(
          WatchEntry(
            drama: drama('second'),
            episode: 2,
            position: 10,
            duration: 100,
            updatedAt: DateTime(2026, 2),
          ),
        );
        expect(store.history, isNot(same(cached)));
        final afterSave = store.history;
        expect(store.history, same(afterSave));

        await store.setSourceEnabled('hongguo', false);
        expect(store.history, isEmpty);
        await store.setSourceEnabled('hongguo', true);
        expect(store.history.map((entry) => entry.drama.id), [
          'hongguo:second',
          'hongguo:first',
        ]);
      },
    );

    test(
      'removing entries skips switched-off sources and keeps them',
      () async {
        final store = await _open();
        final third = drama('3', title: '第三部');
        for (final item in [first, second, third]) {
          await store.saveWatch(watching(item));
        }
        await store.setSourceEnabled('hongguo', false);
        await store.removeHistory({first.id});
        await store.setSourceEnabled('hongguo', true);
        expect(store.history, hasLength(3));

        await store.removeHistory({first.id, third.id, 'hongguo:missing'});
        expect(store.history.map((entry) => entry.drama.id), [second.id]);
        expect((await restartStore(store)).history.single.drama.id, second.id);
      },
    );

    test('quiet saves only notify when the visible history changes', () async {
      final store = await _open();
      var notified = 0;
      store.addListener(() => notified++);
      var minute = 0;
      Future<void> save(Drama item, {int episode = 1, bool quiet = true}) =>
          store.saveWatch(
            WatchEntry(
              drama: item,
              episode: episode,
              position: 10.0 + minute,
              duration: 100,
              updatedAt: DateTime(2026, 10, 20, 0, minute++),
            ),
            quiet: quiet,
          );

      await save(first);
      expect(notified, 1);
      await save(first);
      expect(notified, 1);
      expect(store.watched(first.id)?.position, 11);
      await save(first, episode: 2);
      expect(notified, 2);
      await save(second);
      expect(notified, 3);
      await save(first, episode: 2);
      expect(notified, 4);
      await save(first, episode: 2, quiet: false);
      expect(notified, 5);
      expect((await restartStore(store)).watched(first.id)?.position, 15);
    });

    test('quiet watch saves coalesce while critical saves flush', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await openStore(const {}, null, files);
      files.flushes.clear();

      await store.saveWatch(watching(first, position: 10), quiet: true);
      await store.saveWatch(watching(first, position: 15), quiet: true);
      expect(store.watched(first.id)?.position, 15);
      expect(files.flushes, isEmpty);
      await store.flushPendingWrites();
      expect(files.flushes, [true]);
      expect((await restartStore(store)).watched(first.id)?.position, 15);

      await store.saveWatch(watching(first, position: 20), quiet: true);
      await store.saveWatch(watching(first, position: 25), quiet: false);
      await store.flushPendingWrites();
      expect(files.flushes, [true, true]);
      expect((await restartStore(store)).watched(first.id)?.position, 25);

      await store.toggleFavorite(first);
      expect(files.flushes.last, isTrue);

      await store.setThemeMode('dark');
      expect(files.flushes.last, isTrue);
    });

    test(
      'quiet watch saves detect drama and follow updates without jsonEncode',
      () async {
        final store = await _open();
        await store.toggleFavorite(first);
        var notified = 0;
        store.addListener(() => notified++);

        await store.saveWatch(watching(first, position: 10), quiet: true);
        expect(notified, 1);

        await store.saveWatch(watching(first, position: 20), quiet: true);
        expect(notified, 1);

        final updated = Drama(
          id: first.id,
          source: first.source,
          title: first.title,
          episodes: 85,
          tags: const ['热播'],
        );
        await store.saveWatch(watching(updated, position: 30), quiet: true);
        expect(notified, 2);
        expect(store.favorites.single.tags, ['热播']);
        expect(store.following(first.id)?.newEpisodes, 5);
      },
    );
  });

  test('a recent search can be forgotten on its own', () async {
    final store = await _open();
    for (final query in ['甲', '乙', '丙']) {
      await store.rememberSearch(query);
    }
    await store.forgetSearch('乙');
    expect(store.recentSearches, ['丙', '甲']);
    final restarted = await restartStore(store);
    expect(restarted.recentSearches, ['丙', '甲']);
  });

  test('recent searches keep up to 100 entries across backups', () async {
    final store = await _open();
    for (var i = 1; i <= 105; i++) {
      await store.rememberSearch('关键词$i');
    }
    expect(store.recentSearches.length, 100);
    expect(store.recentSearches.first, '关键词105');
    expect(store.recentSearches.last, '关键词6');

    final backup = jsonDecode(await store.exportBackup()) as Map;
    await store.clearRecentSearches();
    await store.importBackup(jsonEncode(backup));
    expect(store.recentSearches.length, 100);
    expect(store.recentSearches.first, '关键词105');
    expect(store.recentSearches.last, '关键词6');

    final library = (backup['libraries'] as Map)['default'] as Map;
    library['recentSearches'] = [for (var i = 0; i <= 100; i++) '词$i'];
    await expectLater(
      store.importBackup(jsonEncode(backup)),
      throwsFormatException,
    );
  });

  test('WebDAV snapshot keeps combined favorites after restart', () async {
    final store = await _open();
    await store.toggleFavorite(first);
    final snapshot = await store.exportSyncSnapshot();
    await store.toggleFavorite(first);
    expect(store.favorites, isEmpty);
    expect(
      await store.applySyncSnapshot(snapshot, epoch: store.profileEpoch),
      isTrue,
    );
    final restarted = await restartStore(store);
    expect(restarted.favorites.single.id, first.id);
    expect(restarted.following(first.id), isNotNull);
    final restored = await restarted.exportSyncSnapshot();
    expect(
      restored.followStates[first.id]?.toJson(),
      snapshot.followStates[first.id]?.toJson(),
    );
  });

  group('incremental persistence', () {
    late _PatchFiles files;
    late LocalStore store;
    final other = drama('other');
    final seasons = [
      DramaSeason(number: 1, drama: first),
      DramaSeason(number: 2, drama: second),
    ];
    setUp(() async {
      files = _PatchFiles();
      store = await openStore(const {}, null, files);
    });

    test(
      'eight mutation paths send only changed rows and linked states',
      () async {
        await store.toggleFavorite(other);
        await store.saveWatch(watching(other));
        await store.toggleFavorite(first);
        expect(files.follows.last.dramas, [first.id]);
        expect(files.follows.last.states, {first.id});
        await store.observeFollowSeasonsBatch({
          first.id: seasons,
        }, baseline: false);
        expect(files.follows.last.dramas, isEmpty);
        expect(files.follows.last.states, {first.id});
        expect(store.following(first.id)?.unreadSeasons, hasLength(1));

        await store.saveWatch(watching(second));
        expect(files.history.last.rows.single.drama.id, second.id);
        expect(files.follows.last.dramas, isEmpty);
        expect(files.follows.last.states, {first.id});
        expect(store.following(first.id)?.unreadSeasons, isEmpty);
        await store.toggleFavorite(second);
        expect(files.follows.last.dramas, [second.id]);
        expect(files.follows.last.states, {first.id, second.id});
        expect(store.following(first.id)?.seriesSeasons, isEmpty);

        await store.refreshDramas([
          drama('2', title: '更新', episodes: 88),
          other,
        ]);
        expect(files.history.last.rows.single.drama.title, '更新');
        expect(files.follows.last.dramas, [second.id]);
        expect(files.follows.last.states, {second.id});
        await store.markUpdatesReadBatch([second.id, other.id]);
        expect(files.follows.last.dramas, isEmpty);
        expect(files.follows.last.states, {second.id});
        expect(store.following(second.id)?.newEpisodes, 0);
        await store.saveWatch(watching(drama('2', title: '又更新', episodes: 92)));
        expect(files.history.last.rows.single.drama.episodes, 92);
        expect(files.follows.last.dramas, [second.id]);
        expect(files.follows.last.states, {second.id});
        await store.removeFavorites({first.id, second.id, 'missing'});
        expect(files.follows.last.deleted, {first.id, second.id});
        expect(files.follows.last.dramas, isEmpty);
        expect(files.follows.last.states, isEmpty);
        await store.removeHistory({second.id, 'missing'});
        expect(files.history.last.deleted, {second.id});
        expect(files.history.last.rows, isEmpty);
        await store.clearHistory();
        expect(files.history.last.clear, isTrue);
        expect(files.history.last.rows, isEmpty);
        expect(files.history.last.deleted, isEmpty);
        expect(files.fullWrites, isEmpty);
        await store.reload();
        expect(store.history, isEmpty);
        expect(store.favorites.single.id, other.id);
        expect(
          files.libraryWrites,
          contains((history: true, favorites: true, syncMeta: false)),
        );
      },
    );

    test(
      'failed patches and metadata writes never commit the in-memory change',
      () async {
        await store.saveWatch(watching(first));
        await store.toggleFavorite(first);
        final before = await store.exportSyncSnapshot();
        final history = store.history;
        final favorites = store.favorites;
        files.fail = 'history';
        await expectLater(store.saveWatch(watching(second)), throwsStateError);
        await expectLater(store.removeHistory({first.id}), throwsStateError);
        await expectLater(store.clearHistory(), throwsStateError);
        files.fail = 'favorites';
        await expectLater(store.toggleFavorite(second), throwsStateError);
        await expectLater(store.removeFavorites({first.id}), throwsStateError);
        await expectLater(
          store.observeFollowSeasonsBatch({first.id: seasons}),
          throwsStateError,
        );
        final updated = drama('1', title: '更新', episodes: 92);
        await expectLater(
          store.saveWatch(watching(updated, position: 50)),
          throwsStateError,
        );
        await expectLater(store.refreshDramas([updated]), throwsStateError);
        files.fail = 'syncMeta';
        await expectLater(store.toggleFavorite(second), throwsStateError);
        await expectLater(store.clearHistory(), throwsStateError);
        expect(store.history, same(history));
        expect(store.favorites, same(favorites));
        expect(store.watched(first.id)?.position, 10);
        expect(store.following(first.id)?.knownEpisodes, 80);
        expect(store.following(first.id)?.seasonsSeeded, isFalse);
        expect(
          (await store.exportSyncSnapshot()).meta.toJson(),
          before.meta.toJson(),
        );
        expect(files.fullWrites, isEmpty);
        await store.reload();
        expect(store.history.map((row) => row.drama.id), [first.id]);
        expect(store.favorites.map((item) => item.id), [first.id]);
        expect(
          (await store.exportSyncSnapshot()).meta.toJson(),
          before.meta.toJson(),
        );
      },
    );

    test(
      'quiet resurrection commits history favorites and metadata together',
      () async {
        await store.toggleFavorite(first);
        await store.saveWatch(watching(first));
        await store.removeHistory({first.id});
        final before = await store.exportSyncSnapshot();
        final updated = drama('1', title: '更新', episodes: 92);
        files.fail = 'syncMeta';
        await expectLater(
          store.saveWatch(watching(updated), quiet: true),
          throwsStateError,
        );
        await store.reload();
        expect(store.history, isEmpty);
        expect(store.favorites.single.episodes, 80);
        expect(
          (await store.exportSyncSnapshot()).meta.toJson(),
          before.meta.toJson(),
        );
        files.fail = null;
        await store.saveWatch(watching(updated), quiet: true);
        expect(files.libraryWrites.last, (
          history: true,
          favorites: true,
          syncMeta: true,
        ));
        await store.reload();
        expect(store.watched(first.id)?.drama.episodes, 92);
        expect(store.favorites.single.episodes, 92);
        expect(
          (await store.exportSyncSnapshot()).meta.historyDeletedAt,
          isNot(contains(first.id)),
        );
      },
    );

    test('reload preserves committed deletion tombstones', () async {
      await store.toggleFavorite(first);
      await store.toggleFavorite(first);
      await store.saveWatch(watching(second));
      await store.clearHistory();
      await store.reload();
      final meta = (await store.exportSyncSnapshot()).meta;
      expect(store.isFavorite(first.id), isFalse);
      expect(meta.favoriteDeletedAt, contains(first.id));
      expect(store.history, isEmpty);
      expect(meta.historyClearedAt, greaterThan(0));
    });

    test(
      'failed quiet flush retries with backoff and reloads from disk',
      () async {
        await store.saveWatch(watching(first), quiet: true);
        files.fail = 'history';
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(files.history, isEmpty);
        expect(files.historyAttempts, 1);
        files.fail = null;
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(files.historyAttempts, 1);
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(files.historyAttempts, 2);
        expect(files.history.single.rows.single.drama.id, first.id);
        await store.reload();
        expect(store.watched(first.id)?.position, 10);
      },
    );

    test(
      'retry is cancelled by clear or a successful profile switch',
      () async {
        await store.saveProfile(
          name: '访客',
          sources: ['hongguo'],
          download: false,
        );
        final target = store.profiles.last.id;
        await store.saveWatch(watching(first), quiet: true);
        files.fail = 'history';
        await expectLater(store.flushPendingWrites(), throwsStateError);
        await expectLater(store.switchProfile(target), throwsStateError);
        expect(store.profile.id, 'default');
        files.fail = null;
        await store.switchProfile(target);
        final saved = files.historyAttempts;
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(files.historyAttempts, saved);
        expect(files.history.single.name, 'users/default/history.json');
        await store.switchProfile('default');
        await store.reload();
        expect(store.watched(first.id)?.position, 10);
        await store.saveWatch(watching(second), quiet: true);
        files.fail = 'history';
        await expectLater(store.flushPendingWrites(), throwsStateError);
        files.fail = null;
        await store.clearHistory();
        final cleared = files.historyAttempts;
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(files.historyAttempts, cleared);
        await store.reload();
        expect(store.history, isEmpty);
      },
    );

    test('dispose flushes once and never schedules a failed retry', () async {
      final disposedFiles = _PatchFiles();
      final disposedStore = await LocalStore.open(
        store.preferences,
        disposedFiles,
      );
      await disposedStore.saveWatch(watching(first), quiet: true);
      disposedFiles.fail = 'history';
      disposedStore.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(disposedFiles.historyAttempts, 1);
      disposedFiles.fail = null;
      final reopened = await LocalStore.open(store.preferences, disposedFiles);
      expect(reopened.history, isEmpty);
      reopened.dispose();
    });

    test(
      'blocked reload cancels retry and preserves the persisted history',
      () async {
        await store.saveWatch(watching(first), quiet: true);
        files.fail = 'history';
        await expectLater(store.flushPendingWrites(), throwsStateError);
        files.fail = null;
        final users = files.contents['users.json']!;
        files.contents['users.json'] = '[]';
        await store.reload();
        expect(store.configurationError, isNotNull);
        final saved = files.historyAttempts;
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(files.historyAttempts, saved);
        files.contents['users.json'] = users;
        await store.reload();
        expect(store.watched(first.id)?.position, 10);
      },
    );

    test(
      'debounce sends each changed id once and keeps the newest equal timestamp first',
      () async {
        await store.saveWatch(watching(other));
        files.history.clear();
        await store.saveWatch(watching(first), quiet: true);
        await store.saveWatch(watching(second), quiet: true);
        await store.saveWatch(watching(first, position: 42), quiet: true);
        expect(files.history, isEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(files.history.single.rows.map((row) => row.drama.id), [
          second.id,
          first.id,
        ]);
        expect(files.history.single.rows.last.position, 42);
        await store.flushPendingWrites();
        expect(files.history, hasLength(1));
        await store.reload();
        expect(store.history.map((row) => row.drama.id), [
          first.id,
          second.id,
          other.id,
        ]);
        expect(files.fullWrites, isEmpty);
      },
    );

    test(
      'evicted rows do not return after a quiet insert is removed',
      () async {
        files.contents['users/default/history.json'] = jsonEncode([
          for (var i = 0; i < 300; i++) watching(drama('base$i')).toJson(),
        ]);
        await store.reload();
        await store.saveWatch(watching(first), quiet: true);
        expect(store.history.length, 300);
        expect(store.history.first.drama.id, first.id);
        await store.removeHistory({first.id});
        await store.flushPendingWrites();
        expect(files.history.single.rows, isEmpty);
        expect(files.history.single.deleted, {first.id, drama('base299').id});
        await store.reload();
        expect(store.history, hasLength(299));
        expect(store.watched(drama('base299').id), isNull);
        expect(files.fullWrites, isEmpty);
      },
    );

    test(
      'failed quiet flush is retryable and a critical save merges pending ids',
      () async {
        await store.saveWatch(watching(other));
        files.history.clear();
        await store.saveWatch(watching(first), quiet: true);
        files.fail = 'history';
        await expectLater(store.flushPendingWrites(), throwsStateError);
        files.fail = null;
        await store.saveWatch(watching(second));
        await store.flushPendingWrites();
        expect(files.history.single.rows.map((row) => row.drama.id), [
          first.id,
          second.id,
        ]);
        expect(files.history.single.flush, isTrue);
        expect(files.fullWrites, isEmpty);
      },
    );

    test(
      'deletes, clear and remote replacement supersede pending quiet saves',
      () async {
        final snapshot = await store.exportSyncSnapshot();
        await store.saveWatch(watching(first), quiet: true);
        await store.saveWatch(watching(second), quiet: true);
        await store.removeHistory({first.id});
        await store.flushPendingWrites();
        expect(files.history.single.rows.single.drama.id, second.id);
        expect(files.history.single.deleted, {first.id});
        await store.saveWatch(watching(second, position: 22), quiet: true);
        await store.clearHistory();
        await store.flushPendingWrites();
        expect(files.history, hasLength(2));
        expect(files.history.last.clear, isTrue);
        expect(files.history.last.rows, isEmpty);
        expect(files.fullWrites, isEmpty);
        await store.reload();
        expect(store.history, isEmpty);
        await store.saveWatch(watching(other), quiet: true);
        await store.applySyncSnapshot(snapshot, epoch: store.profileEpoch);
        await store.flushPendingWrites();
        await store.reload();
        expect(files.history, hasLength(2));
        expect(store.history, isEmpty);
      },
    );

    test(
      'profile switching and backup flush only the owning profile',
      () async {
        await store.saveProfile(
          name: '访客',
          sources: ['hongguo'],
          download: false,
        );
        final id = store.profiles.last.id;
        await store.setFavoriteForProfile(id, first, following: true);
        expect(files.follows.single.name, 'users/$id/favorites.json');
        expect(files.follows.single.states, {first.id});
        await store.saveWatch(watching(first), quiet: true);
        await store.switchProfile(id);
        expect(files.history.single.name, 'users/default/history.json');
        expect(files.history.single.flush, isTrue);
        expect(store.history, isEmpty);
        expect(store.favorites.single.id, first.id);
        expect(
          (await store.exportSyncSnapshot()).meta.favoriteUpdatedAt,
          contains(first.id),
        );
        await store.saveWatch(watching(second), quiet: true);
        await store.switchProfile('default');
        expect(files.history.last.name, 'users/$id/history.json');
        await store.setFavoriteForProfile(id, first, following: false);
        expect(files.follows.last.deleted, {first.id});
        await store.saveWatch(watching(first, position: 32), quiet: true);
        final backup = jsonDecode(await store.exportBackup()) as Map;
        expect(
          backup['libraries']['default']['history'].single['position'],
          32,
        );
        expect(
          backup['libraries'][id]['history'].single['drama']['id'],
          second.id,
        );
        expect(backup['libraries'][id]['favorites'], isEmpty);
        expect(files.fullWrites, isEmpty);
      },
    );
  });

  test('erasing all data clears preferences and blocks later writes', () async {
    final store = await _open({'plugin_secret': 'gone'});
    await store.saveWatch(watching(first), quiet: true);
    final leftover = await store.eraseAll(() async {
      await store.files.root.delete(recursive: true);
      return ['locked.log'];
    });
    expect(leftover, ['locked.log']);
    expect(store.preferences.getKeys(), isEmpty);
    await store.setHistoryTab(false);
    await store.saveWatch(watching(second), quiet: true);
    await store.flushPendingWrites();
    expect(store.files.root.existsSync(), isFalse);
  });
}
