import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/telegram_models.dart';
import 'package:duanju_app/telegram_store.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _FakeWebDavServer {
  _FakeWebDavServer._(this._server, this.username, this.password) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final String username;
  final String password;
  final Set<String> collections = {'/dav/'};
  final Map<String, ({List<int> content, String etag})> files = {};
  int _rev = 0;
  int getRequests = 0;
  int putRequests = 0;
  int deleteRequests = 0;
  Future<void> Function()? beforeManifestPut;
  bool conflictNextPut = false;
  bool weakEtag = false;

  WebDavConfig get config => WebDavConfig(
    url: baseUrl,
    directory: 'guoapp',
    username: username,
    password: password,
    autoSync: false,
  );

  SyncShard shard(String name) {
    final path = files.keys.singleWhere(
      (key) => key.endsWith('/manifest.json'),
    );
    final descriptor = SyncManifest.decode(
      utf8.decode(files[path]!.content),
    ).shards[name]!;
    final chunk = files[path.replaceFirst('manifest.json', descriptor.path)]!;
    return SyncShard.decodeGzip(
      name,
      chunk.content,
      expectedHash: descriptor.hash,
    );
  }

  List<int>? conflictContent;

  String get baseUrl => 'http://127.0.0.1:${_server.port}/dav/';

  static Future<_FakeWebDavServer> start({
    String username = 'alice',
    String password = 'secret',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _FakeWebDavServer._(server, username, password);
  }

  Future<void> close() => _server.close(force: true);

  bool _authorized(HttpRequest request) {
    final expected =
        'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    return request.headers.value(HttpHeaders.authorizationHeader) == expected;
  }

  Future<void> _handle(HttpRequest request) async {
    if (!_authorized(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set(HttpHeaders.wwwAuthenticateHeader, 'Basic realm="dav"');
      await request.response.close();
      return;
    }
    final reqPath = request.uri.path;
    switch (request.method) {
      case 'PROPFIND':
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        request.response.statusCode = collections.contains(normalized)
            ? 207
            : HttpStatus.notFound;
        await request.response.close();
      case 'MKCOL':
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        if (collections.contains(normalized)) {
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
          return;
        }
        final trimmed = normalized.substring(0, normalized.length - 1);
        final slash = trimmed.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${trimmed.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        collections.add(normalized);
        request.response.statusCode = HttpStatus.created;
        await request.response.close();
      case 'GET':
        getRequests++;
        final entry = files[reqPath];
        if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        if (request.headers.value(HttpHeaders.ifNoneMatchHeader) ==
            entry.etag) {
          request.response
            ..statusCode = HttpStatus.notModified
            ..headers.set(HttpHeaders.etagHeader, entry.etag);
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = reqPath.endsWith('.gz')
              ? ContentType('application', 'gzip')
              : ContentType.json
          ..headers.set(HttpHeaders.etagHeader, entry.etag)
          ..add(entry.content);
        await request.response.close();
      case 'PUT':
        putRequests++;
        final slash = reqPath.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${reqPath.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        final content = await request.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        if (reqPath.endsWith('/manifest.json')) {
          final action = beforeManifestPut;
          beforeManifestPut = null;
          await action?.call();
        }
        if (conflictNextPut &&
            conflictContent != null &&
            reqPath.endsWith('/manifest.json')) {
          conflictNextPut = false;
          final remoteEtag = '"v${++_rev}"';
          files[reqPath] = (content: conflictContent!, etag: remoteEtag);
          request.response.statusCode = HttpStatus.preconditionFailed;
          await request.response.close();
          return;
        }
        final current = files[reqPath];
        final ifMatch = request.headers.value(HttpHeaders.ifMatchHeader);
        if (ifMatch != null && (current == null || current.etag != ifMatch)) {
          request.response.statusCode = HttpStatus.preconditionFailed;
          await request.response.close();
          return;
        }
        final etag = weakEtag ? 'W/"v${++_rev}"' : '"v${++_rev}"';
        files[reqPath] = (content: content, etag: etag);
        request.response
          ..statusCode = HttpStatus.created
          ..headers.set(HttpHeaders.etagHeader, etag);
        await request.response.close();
      case 'DELETE':
        deleteRequests++;
        files.remove(reqPath);
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
      default:
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
    }
  }
}

class _CredentialRepository extends FakeRepository {
  String credential = '';
  final savedCredentials = <String>[];
  final credentialsByProfile = <String, String>{};
  Completer<void>? loadStarted;
  Completer<void>? firstLoadGate;

  @override
  Future<String> loadWebDavCredential() async {
    reads++;
    final profileId = store?.profile.id;
    if (!(loadStarted?.isCompleted ?? true)) loadStarted!.complete();
    final gate = firstLoadGate;
    if (gate != null) {
      firstLoadGate = null;
      await gate.future;
    }
    if (store?.locked == true || failRead) {
      throw AppFailure('credential unavailable');
    }
    return credentialsByProfile[profileId] ?? credential;
  }

  LocalStore? store;
  bool failRead = false;
  int reads = 0;

  @override
  Future<void> saveWebDavCredential(String value) async {
    savedCredentials.add(value);
    credential = value;
  }
}

Future<LocalStore> _newStore() => openStore(const {}, null, temporaryFiles());

Future<void> _waitForSync(
  WebDavSyncController sync,
  bool Function() done,
) async {
  for (var i = 0; i < 200 && (!done() || sync.syncing); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(sync.lastError, isNull);
  expect(sync.syncing, isFalse);
  expect(done(), isTrue);
}

void main() {
  test(
    'Telegram merged shards deterministically trim limits and orphaned group links',
    () {
      final data = TelegramStore(
        groups: [
          for (var id = 0; id <= 100; id++)
            ChannelGroup(id: 'g$id', name: 'Group $id', order: id),
        ],
        preferences: {
          for (var id = 1; id <= 10001; id++)
            id: const ChannelPreference(groupId: 'g100'),
        },
        bookmarks: [
          for (var id = 1; id <= 2001; id++)
            ChannelBookmark(
              message: ChannelMessage(channelId: 1, id: id),
              createdAt: id,
            ),
        ],
      );
      final shard = createTelegramSyncShard(data, 'node');
      final forward = telegramStoreFromShard(shard);
      final backward = telegramStoreFromShard(
        SyncShard(
          'channels',
          Map.fromEntries(shard.fields.entries.toList().reversed),
        ),
      );
      expect(forward.groups, hasLength(100));
      expect(forward.preferences, hasLength(10000));
      expect(forward.bookmarks, hasLength(2000));
      expect(
        forward.preferences.values.every(
          (preference) => preference.groupId.isEmpty,
        ),
        isTrue,
      );
      expect(forward.bookmarks.first.message.id, 2001);
      expect(forward.bookmarks.last.message.id, 2);
      expect(forward.toJson(), backward.toJson());
      final restored = TelegramStore.fromJson(forward.toJson());
      expect(restored.preferences.containsKey(10001), isFalse);
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'Telegram channels sync across devices without credentials or vault hashes',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final storeA = await _newStore(), storeB = await _newStore();
      final syncA = WebDavSyncController(storeA, nodeId: 'device-a'),
          syncB = WebDavSyncController(storeB, nodeId: 'device-b');
      addTearDown(syncA.dispose);
      addTearDown(syncB.dispose);
      await syncA.saveConfig(server.config);
      await syncB.saveConfig(server.config);
      await storeA.saveChannelGroup(
        const ChannelGroup(id: 'news', name: '新闻', visible: false),
      );
      await storeA.saveChannelPreference(
        7,
        const ChannelPreference(
          groupId: 'news',
          muted: true,
          lastReadMessageId: 80,
        ),
      );
      await storeA.setChannelBookmark(
        const ChannelMessage(id: 100, channelId: 7, text: 'snapshot'),
        true,
      );
      await storeA.setChannelVaultPin('5678');
      await syncA.syncNow();
      await syncB.syncNow();
      expect(storeB.telegram.preference(7).muted, isTrue);
      expect(storeB.telegram.preference(7).lastReadMessageId, 80);
      expect(storeB.telegram.groupVisible('news'), isFalse);
      expect(storeB.telegram.bookmarks.single.message.text, 'snapshot');
      final cloud = server.shard('channels').content;
      for (final forbidden in [
        'api_hash',
        'apiHash',
        'session',
        'vaultPinHash',
        'vaultSalt',
      ]) {
        expect(cloud, isNot(contains(forbidden)));
      }
      await storeB.removeChannelGroup('news');
      await storeB.setChannelBookmark(
        const ChannelMessage(id: 100, channelId: 7),
        false,
      );
      await syncB.syncNow();
      await syncA.syncNow();
      expect(storeA.telegram.groups, isEmpty);
      expect(storeA.telegram.preference(7).groupId, isEmpty);
      expect(storeA.telegram.bookmarks, isEmpty);
      expect(storeA.telegram.vaultPinHash, isNotEmpty);
      expect(storeB.telegram.vaultPinHash, isEmpty);
    },
  );

  for (final damage in ['corrupt files', 'invalid rows', 'backup fallback']) {
    test(
      'auto sync restores $damage but propagates deliberate deletions',
      () async {
        final server = await _FakeWebDavServer.start();
        addTearDown(server.close);
        final store = await _newStore();
        final sync = WebDavSyncController(store);
        addTearDown(sync.dispose);
        await sync.saveConfig(server.config.copyWith(autoSync: true));
        final record = drama('lost');
        await store.saveWatch(watching(record));
        await store.toggleFavorite(record);
        await sync.syncNow();
        final before = server.getRequests;
        for (final name in ['history', 'favorites']) {
          final path = '${store.files.root.path}/users/default/$name.json';
          if (damage == 'invalid rows') {
            File(path).writeAsStringSync('[{"invalid":true}]');
          } else {
            File(path).writeAsStringSync('{');
            if (damage != 'backup fallback') {
              File('$path.bak').writeAsStringSync('{');
            }
          }
        }
        final damaged = await restartStore(store);
        expect(damaged.incompleteSyncShards, {'history', 'follows'});
        await damaged.saveProfile(
          name: '访客',
          sources: ['hongguo'],
          download: false,
        );
        await damaged.switchProfile(damaged.profiles.last.id);
        expect(damaged.incompleteSyncShards, isEmpty);
        await damaged.switchProfile('default');
        final restarted = await restartStore(damaged);
        expect(restarted.incompleteSyncShards, {'history', 'follows'});
        final recovering = WebDavSyncController(
          restarted,
          startDelay: Duration.zero,
        );
        addTearDown(recovering.dispose);
        await _waitForSync(recovering, () => server.getRequests > before);
        expect(restarted.incompleteSyncShards, isEmpty);
        expect(restarted.history.single.drama.id, record.id);
        expect(restarted.favorites.single.id, record.id);
        expect(
          server.shard('history').fields.values.any((f) => f.deleted),
          isFalse,
        );
        expect(
          server.shard('follows').fields.values.any((f) => f.deleted),
          isFalse,
        );
        final restored = await restartStore(restarted);
        expect(restored.incompleteSyncShards, isEmpty);
        expect(restored.history.single.drama.id, record.id);
        expect(restored.favorites.single.id, record.id);
        await restarted.clearHistory();
        await restarted.toggleFavorite(record);
        await recovering.syncNow();
        expect(
          server.shard('history').fields.values.every((f) => f.deleted),
          isTrue,
        );
        expect(
          server.shard('follows').fields.values.every((f) => f.deleted),
          isTrue,
        );
      },
    );
  }

  for (final shard in ['history', 'follows']) {
    test(
      'degraded $shard restores the cloud value without uploading stale data',
      () async {
        final server = await _FakeWebDavServer.start();
        addTearDown(server.close);
        final store = await _newStore();
        final sync = WebDavSyncController(
          store,
          debounceDelay: const Duration(hours: 1),
        );
        addTearDown(sync.dispose);
        await sync.saveConfig(server.config.copyWith(autoSync: true));
        final item = drama('restore', episodes: 1);
        await store.saveWatch(watching(item, episode: 1));
        await store.toggleFavorite(item);
        await sync.syncNow();
        await store.saveWatch(
          watching(drama('restore', episodes: 5), episode: 5),
        );
        await sync.syncNow();
        final cloud = server.shard(shard);
        final puts = server.putRequests, gets = server.getRequests;
        final dir = '${store.files.root.path}/users/default';
        if (shard == 'history') {
          File('$dir/history.json').writeAsStringSync('{');
        } else {
          final file = File('$dir/favorites.json');
          final data = jsonDecode(file.readAsStringSync()) as Map;
          data['followStates'][item.id] = 'broken';
          file.writeAsStringSync(jsonEncode(data));
        }
        final restarted = await restartStore(store);
        expect(restarted.incompleteSyncShards, {shard});
        if (shard == 'history') {
          expect(restarted.watched(item.id)?.episode, 1);
        } else {
          expect(restarted.following(item.id)?.readEpisodes, 5);
          expect(restarted.recoveredCorruptRecordCount, 1);
        }
        final recovering = WebDavSyncController(
          restarted,
          startDelay: Duration.zero,
        );
        addTearDown(recovering.dispose);
        await _waitForSync(recovering, () => server.getRequests > gets);
        expect(server.putRequests, puts);
        expect(server.shard(shard).content, cloud.content);
        final remote = syncSnapshotFromShards({
          'history': server.shard('history'),
          'follows': server.shard('follows'),
        });
        expect(remote.history.single.episode, 5);
        expect(remote.followStates[item.id]?.readEpisodes, 1);
        for (final current in [restarted, await restartStore(restarted)]) {
          expect(current.watched(item.id)?.episode, 5);
          expect(current.following(item.id)?.newEpisodes, 4);
          expect(current.incompleteSyncShards, isEmpty);
        }
      },
    );
  }

  test(
    'degraded history keeps only new records after cloud clear and deletion',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final local = await _newStore(), other = await _newStore();
      final sync = WebDavSyncController(local),
          peer = WebDavSyncController(other);
      addTearDown(sync.dispose);
      addTearDown(peer.dispose);
      await sync.saveConfig(server.config);
      await peer.saveConfig(server.config);
      final removed = drama('removed');
      await local.saveWatch(watching(removed));
      await sync.syncNow();
      await peer.syncNow();
      await other.clearHistory();
      await peer.syncNow();
      final cloud = server.shard('history');
      final boundary = cloud.fields['history/*']!.clock.physicalMs;
      final added = drama('added');
      final stale = drama('stale');
      WatchEntry entry(Drama item, int delta) => WatchEntry(
        drama: item,
        episode: 1,
        position: 1,
        duration: 10,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(boundary + delta),
      );
      await local.files.write('users/default/history.json', [
        entry(removed, 1).toJson(),
        entry(stale, -1).toJson(),
        entry(added, 1).toJson(),
        'invalid',
      ]);
      await local.reload();
      expect(local.incompleteSyncShards, {'history'});
      await sync.syncNow();
      final recovered = server.shard('history');
      expect(recovered.fields.length, cloud.fields.length + 1);
      for (final field in cloud.fields.entries) {
        expect(recovered.fields[field.key]!.toJson(), field.value.toJson());
      }
      expect(local.history.single.drama.id, added.id);
      await peer.syncNow();
      expect(other.history.single.drama.id, added.id);
    },
  );

  test(
    'corrupt settings restore searches preferences and sources before clearing guards',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final store = await _newStore();
      final sync = WebDavSyncController(store);
      addTearDown(sync.dispose);
      await sync.saveConfig(server.config);
      await store.rememberSearch('safe');
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(speed: 2),
      );
      await store.setSourcePinned('hongguo', true);
      await sync.syncNow();
      for (final name in ['settings.json', 'users/default/settings.json']) {
        for (final suffix in ['', '.bak']) {
          File('${store.files.root.path}/$name$suffix').writeAsStringSync('{');
        }
      }
      await store.reload();
      expect(store.incompleteSyncShards, {'follows', 'prefs', 'sources'});
      await sync.syncNow();
      final restarted = await restartStore(store);
      expect(restarted.incompleteSyncShards, isEmpty);
      expect(restarted.recentSearches, ['safe']);
      expect(restarted.playbackPreferences.speed, 2);
      expect(restarted.isSourcePinned('hongguo'), isTrue);
    },
  );

  test(
    'push stamps live history and searches after remote clear boundaries',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final a = await _newStore(), b = await _newStore();
      final syncA = WebDavSyncController(a), syncB = WebDavSyncController(b);
      addTearDown(syncA.dispose);
      addTearDown(syncB.dispose);
      await syncA.saveConfig(server.config);
      await syncB.saveConfig(server.config);
      await b.saveWatch(watching(drama('old')));
      await b.rememberSearch('old');
      await syncB.syncNow();
      await b.clearHistory();
      await b.clearRecentSearches();
      await syncB.syncNow();
      expect(server.shard('history').fields['history/*']?.deleted, isTrue);
      expect(server.shard('follows').fields['searches/*']?.deleted, isTrue);
      final item = drama('live'), older = drama('older');
      await a.saveWatch(
        WatchEntry(
          drama: older,
          episode: 1,
          position: 20,
          duration: 100,
          updatedAt: DateTime(2025),
        ),
      );
      await a.saveWatch(watching(item));
      await a.rememberSearch('first');
      await a.rememberSearch('second');
      await syncA.pushOverwrite();
      final remote = syncSnapshotFromShards({
        'history': server.shard('history'),
        'follows': server.shard('follows'),
      });
      expect(remote.history.map((entry) => entry.drama.id), [
        item.id,
        older.id,
      ]);
      expect(remote.recentSearches, ['second', 'first']);
      await syncB.syncNow();
      for (final device in [a, b]) {
        expect(device.history.map((entry) => entry.drama.id), [
          item.id,
          older.id,
        ]);
        expect(device.recentSearches, ['second', 'first']);
      }
    },
  );

  test('non-admin V2 merge push and pull never export subscriptions', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    Future<WebDavSyncController> viewer() async {
      final store = await _newStore();
      await store.saveProfile(
        name: 'reader',
        sources: ['hongguo'],
        download: false,
      );
      await store.switchProfile(store.profiles.last.id);
      await store.preferences.setString(
        'webdav.config',
        jsonEncode(
          server.config.copyWith(password: '', syncPreferences: false).toJson(),
        ),
      );
      final repo = NativeRepository(
        request: (body) async => {
          'ok': true,
          'data': {'credential': 'secret'},
        },
      )..access = store;
      await expectLater(
        repo.exportSyncSources(store),
        throwsA(isA<AppFailure>()),
      );
      final sync = WebDavSyncController(
        store,
        repository: repo,
        clientFactory: WebDavClient.new,
      );
      addTearDown(sync.dispose);
      return sync;
    }

    final a = await viewer(), b = await viewer();
    await a.store.saveWatch(watching(drama('a')));
    await a.pushOverwrite();
    await b.store.toggleFavorite(drama('b'));
    final result = await b.syncNow();
    expect(result.downloaded && result.uploaded, isTrue);
    await a.pullOverwrite();
    expect(a.store.favorites.single.id, drama('b').id);
    expect(b.store.history.single.drama.id, drama('a').id);
  });

  test(
    'cold-start lock defers credentials and unlock resumes authenticated sync',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final seed = await _newStore();
      await seed.saveProfile(
        id: 'default',
        name: 'admin',
        sources: [],
        download: true,
        pin: '123456',
      );
      await seed.preferences.setString(
        'webdav.config',
        jsonEncode(
          server.config.copyWith(password: '', autoSync: true).toJson(),
        ),
      );
      final store = await restartStore(seed);
      expect(store.locked, isTrue);
      final repo = _CredentialRepository()
        ..store = store
        ..credential = 'secret';
      final sync = WebDavSyncController(
        store,
        repository: repo,
        startDelay: Duration.zero,
      );
      addTearDown(sync.dispose);
      await expectLater(sync.syncNow(), throwsStateError);
      expect(repo.reads, 0);
      await store.switchProfile('default', pin: '123456');
      await Future.wait([
        sync.ensureCredentialLoaded(),
        sync.ensureCredentialLoaded(),
      ]);
      await _waitForSync(sync, () => server.putRequests > 0);
      await sync.syncNow();
      expect(repo.reads, 1);
      expect(sync.config.password, 'secret');
      expect(repo.savedCredentials, isEmpty);
    },
  );

  test('failed credential read cannot save an empty password', () async {
    final store = await _newStore();
    final repo = _CredentialRepository()
      ..credential = 'secret'
      ..failRead = true;
    final sync = WebDavSyncController(store, repository: repo);
    addTearDown(sync.dispose);
    await expectLater(
      sync.saveConfig(const WebDavConfig(url: 'http://localhost/')),
      throwsA(isA<AppFailure>()),
    );
    expect(repo.savedCredentials, isEmpty);
    repo.failRead = false;
    await sync.ensureCredentialLoaded();
    expect(sync.config.password, 'secret');
  });

  test(
    'unconfigured WebDAV does not eagerly read credentials across profile changes',
    () async {
      final store = await _newStore();
      final repo = _CredentialRepository()
        ..store = store
        ..credential = 'secret';
      final sync = WebDavSyncController(store, repository: repo);
      addTearDown(sync.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(repo.reads, 0);
      expect(sync.lastError, isNull);

      await store.saveProfile(
        name: 'viewer',
        sources: ['hongguo'],
        download: false,
      );
      final viewer = store.profiles.firstWhere((profile) => !profile.admin);
      await store.switchProfile(viewer.id);
      await store.switchProfile('default');
      await Future<void>.delayed(Duration.zero);

      expect(repo.reads, 0);
      expect(sync.lastError, isNull);
    },
  );

  test(
    'corrupt credentials allow explicit replacement and clearing but reject empty save',
    () async {
      final store = await _newStore();
      final configured = const WebDavConfig(
        url: 'http://localhost:80/',
        directory: 'guoapp',
      );
      await store.preferences.setString(
        'webdav.config',
        jsonEncode(configured.toJson()),
      );
      final repo = _CredentialRepository()
        ..store = store
        ..credential = 'old-secret'
        ..failRead = true;
      final sync = WebDavSyncController(store, repository: repo);
      addTearDown(sync.dispose);

      await expectLater(
        sync.saveConfig(configured),
        throwsA(isA<AppFailure>()),
      );
      expect(repo.savedCredentials, isEmpty);

      await sync.saveConfig(configured.copyWith(password: 'new-secret'));
      expect(sync.config.password, 'new-secret');
      expect(repo.savedCredentials, ['new-secret']);

      await sync.clearConfig();
      expect(sync.configured, isFalse);
      expect(sync.config.password, isEmpty);
      expect(repo.savedCredentials, ['new-secret', '']);
      expect(store.preferences.getString('webdav.config'), isNull);
    },
  );

  test(
    'credential loads serialize across rapid profile epochs and reject stale callers',
    () async {
      final store = await _newStore();
      await store.saveProfile(
        name: 'viewer',
        sources: ['hongguo'],
        download: false,
      );
      final viewer = store.profiles.firstWhere((profile) => !profile.admin);
      await store.preferences.setString(
        'webdav.config',
        jsonEncode(
          const WebDavConfig(
            url: 'http://localhost:80/',
            directory: 'guoapp',
          ).toJson(),
        ),
      );
      final gate = Completer<void>();
      final repo = _CredentialRepository()
        ..store = store
        ..credential = 'fallback'
        ..credentialsByProfile['default'] = 'default-secret'
        ..credentialsByProfile[viewer.id] = 'viewer-secret'
        ..loadStarted = Completer<void>()
        ..firstLoadGate = gate;
      final sync = WebDavSyncController(store, repository: repo);
      addTearDown(sync.dispose);
      await repo.loadStarted!.future;
      final stale = sync.ensureCredentialLoaded();

      await store.switchProfile(viewer.id);
      await store.switchProfile('default');
      final current = sync.ensureCredentialLoaded();
      gate.complete();

      await expectLater(stale, throwsA(isA<StateError>()));
      await current;
      expect(repo.reads, 2);
      expect(sync.config.password, 'default-secret');
    },
  );

  test(
    'reverting a preference during upload stays local and dirty for next sync',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final store = await _newStore();
      final sync = WebDavSyncController(
        store,
        debounceDelay: const Duration(hours: 1),
      );
      addTearDown(sync.dispose);
      await sync.saveConfig(server.config.copyWith(autoSync: true));
      await sync.syncNow();
      final original = store.playbackPreferences;
      await store.setPlaybackPreferences(original.copyWith(speed: 2));
      server.beforeManifestPut = () => store.setPlaybackPreferences(original);
      await sync.syncNow();
      expect(store.playbackPreferences.speed, original.speed);
      expect(server.shard('prefs').fields['playback/speed']!.value, 2);
      final puts = server.putRequests;
      sync.onPaused();
      await _waitForSync(sync, () => server.putRequests > puts);
      expect(
        server.shard('prefs').fields['playback/speed']!.value,
        original.speed,
      );
    },
  );

  test(
    'WebDavClient tests connection, creates nested folder, uploads and handles 304',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp/sub',
        username: 'alice',
        password: 'secret',
      );
      final client = WebDavClient(config);

      await client.testConnection();
      expect(server.collections, contains('/dav/guoapp/'));
      expect(server.collections, contains('/dav/guoapp/sub/'));

      final missing = await client.download('sync-default.json');
      expect(missing.notFound, isTrue);

      final etag = await client.upload('sync-default.json', '{"hello":1}');
      expect(etag, isNotNull);

      final downloaded = await client.download('sync-default.json');
      expect(downloaded.content, '{"hello":1}');
      expect(downloaded.etag, etag);

      final cached = await client.download(
        'sync-default.json',
        ifNoneMatch: etag,
      );
      expect(cached.notModified, isTrue);

      final wrongPass = WebDavClient(config.copyWith(password: 'wrong'));
      await expectLater(
        wrongPass.testConnection(),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 401),
        ),
      );
    },
  );

  test(
    'two devices bidirectionally merge follows, unfollows, states and watch history',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final storeA = await _newStore();
      final storeB = await _newStore();

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: false,
      );
      final syncA = WebDavSyncController(storeA);
      final syncB = WebDavSyncController(storeB);
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });

      await syncA.saveConfig(config);
      await syncB.saveConfig(config);

      final drama1 = drama('1', title: '第一部', episodes: 50);
      final drama2 = drama('2', title: '第二部', episodes: 40);
      final drama3 = drama('3', title: '第三部', episodes: 60);

      await storeA.toggleFavorite(drama1);
      await storeA.toggleFavorite(drama2);
      await storeA.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 3,
          position: 25,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 10, 0),
        ),
      );

      final firstUpload = await syncA.syncNow();
      expect(firstUpload.uploaded, isTrue);
      expect(firstUpload.downloaded, isFalse);

      final bPull = await syncB.syncNow();
      expect(bPull.downloaded, isTrue);
      expect(storeB.favorites.map((d) => d.id).toSet(), {drama1.id, drama2.id});
      expect(storeB.watched(drama1.id)?.episode, 3);

      await storeB.toggleFavorite(drama2);
      await storeB.toggleFavorite(drama3);
      await storeB.refreshDrama(drama('1', title: '第一部', episodes: 58));
      await storeB.markUpdatesRead(drama1.id);
      await storeB.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 6,
          position: 40,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 11, 0),
        ),
      );

      await syncB.syncNow();

      final aMerge = await syncA.syncNow();
      expect(aMerge.downloaded, isTrue);
      expect(storeA.favorites.map((d) => d.id).toSet(), {drama1.id, drama3.id});
      expect(storeA.isFavorite(drama2.id), isFalse);
      expect(storeA.watched(drama1.id)?.episode, 6);
      expect(storeA.following(drama1.id)?.knownEpisodes, 58);
      expect(storeA.following(drama1.id)?.readEpisodes, 58);

      final backupJson = await storeA.exportBackup();
      expect(backupJson, isNot(contains('secret')));
      expect(backupJson, isNot(contains(server.baseUrl)));
    },
  );

  test(
    '412 conflict re-downloads, merges, and retries with the new ETag',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final localStore = await _newStore();
      final remoteStore = await _newStore();
      final controller = WebDavSyncController(localStore);
      addTearDown(controller.dispose);
      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: false,
      );
      await controller.saveConfig(config);

      final first = drama('first');
      final localOnly = drama('local-only');
      final remoteOnly = drama('remote-only');
      await localStore.toggleFavorite(first);
      await controller.syncNow();
      final manifestPath = server.files.keys.firstWhere(
        (key) => key.endsWith('/manifest.json'),
      );
      final localManifest = server.files[manifestPath]!;

      await remoteStore.toggleFavorite(first);
      await remoteStore.toggleFavorite(remoteOnly);
      final remoteController = WebDavSyncController(remoteStore);
      addTearDown(remoteController.dispose);
      await remoteController.saveConfig(config);
      await remoteController.syncNow();
      final remoteManifest = server.files[manifestPath]!;
      server.files[manifestPath] = localManifest;
      server.conflictContent = remoteManifest.content;
      await localStore.toggleFavorite(localOnly);
      server.conflictNextPut = true;

      final result = await controller.syncNow();
      expect(result.downloaded, isTrue);
      expect(result.uploaded, isTrue);
      expect(server.putRequests, greaterThanOrEqualTo(3));
      expect(localStore.favorites.map((item) => item.id).toSet(), {
        first.id,
        localOnly.id,
        remoteOnly.id,
      });
    },
  );

  test('migrates the legacy V1 profile snapshot into V2 shards', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final store = await _newStore();
    final controller = WebDavSyncController(store);
    addTearDown(controller.dispose);
    await controller.saveConfig(
      WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: false,
      ),
    );
    final local = drama('migration-local');
    final remote = drama('migration-remote');
    await store.toggleFavorite(local);
    final legacy = SyncSnapshot(
      history: const [],
      favorites: [remote],
      followStates: {remote.id: FollowState.initial(remote)},
    ).encode();
    server.files['/dav/guoapp/profile-default.json'] = (
      content: utf8.encode(legacy),
      etag: '"v1"',
    );
    final result = await controller.syncNow();
    expect(result.downloaded, isTrue);
    expect(store.favorites.map((item) => item.id).toSet(), {
      local.id,
      remote.id,
    });
    expect(
      server.files.keys.any((key) => key.endsWith('/manifest.json')),
      isTrue,
    );
  });

  test(
    'credential migration clears the preference and notifies after loading',
    () async {
      final server = await _FakeWebDavServer.start(password: 'legacy-secret');
      addTearDown(server.close);
      final store = await _newStore();
      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'legacy-secret',
        autoSync: false,
      );
      await store.preferences.setString(
        'webdav.config',
        jsonEncode(config.toJson()),
      );
      final repository = _CredentialRepository();
      final controller = WebDavSyncController(store, repository: repository);
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);

      await controller.testConnection(config);

      final stored =
          jsonDecode(store.preferences.getString('webdav.config')!) as Map;
      expect(repository.savedCredentials, ['legacy-secret']);
      expect(repository.credential, 'legacy-secret');
      expect(stored['password'], '');
      expect(controller.config.password, 'legacy-secret');
      expect(notifications, greaterThan(0));
    },
  );

  test('pushOverwrite and pullOverwrite replace target directly', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final storeA = await _newStore();
    final storeB = await _newStore();
    final syncA = WebDavSyncController(storeA);
    final syncB = WebDavSyncController(storeB);
    addTearDown(() {
      syncA.dispose();
      syncB.dispose();
    });

    final config = WebDavConfig(
      url: server.baseUrl,
      directory: 'guoapp',
      username: 'alice',
      password: 'secret',
      autoSync: false,
    );
    await syncA.saveConfig(config);
    await syncB.saveConfig(config);

    final d1 = drama('1', title: '甲');
    final d2 = drama('2', title: '乙');
    await storeA.toggleFavorite(d1);
    await storeA.rememberSearch('甜宠');
    await storeA.rememberSearch('悬疑');
    await syncA.pushOverwrite();

    await storeB.toggleFavorite(d2);
    await storeB.rememberSearch('古装');
    await syncB.pullOverwrite();
    expect(storeB.favorites.map((d) => d.id).toList(), [d1.id]);
    expect(storeB.recentSearches, ['悬疑', '甜宠']);

    await storeB.forgetSearch('甜宠');
    await storeB.rememberSearch('重生');
    await syncB.syncNow();

    final mergedA = await syncA.syncNow();
    expect(mergedA.downloaded, isTrue);
    expect(storeA.recentSearches, ['重生', '悬疑']);

    await storeA.clearRecentSearches();
    await syncA.syncNow();
    await syncB.syncNow();
    expect(storeB.recentSearches, isEmpty);
  });

  test('auto sync debounces edits and flushes dirty state on pause', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final store = await _newStore();
    final controller = WebDavSyncController(
      store,
      startDelay: const Duration(hours: 1),
      debounceDelay: const Duration(hours: 1),
    );
    addTearDown(() {
      controller.dispose();
    });

    await controller.saveConfig(
      WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: true,
      ),
    );

    await store.saveWatch(watching(drama('1'), episode: 2), quiet: true);
    expect(server.putRequests, 0);

    controller.onPaused();
    for (
      var attempt = 0;
      attempt < 40 &&
          !server.files.keys.any((key) => key.endsWith('/manifest.json'));
      attempt++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(
      server.files.keys.any((key) => key.endsWith('/manifest.json')),
      isTrue,
      reason: controller.lastError,
    );
    final manifestPath = server.files.keys.firstWhere(
      (key) => key.endsWith('/manifest.json'),
    );
    final manifest = SyncManifest.decode(
      utf8.decode(server.files[manifestPath]!.content),
    );
    final history = manifest.shards['history']!;
    final chunk = server.files['/dav/guoapp/v2/admin/${history.path}']!;
    expect(
      SyncShard.decodeGzip(
        'history',
        chunk.content,
        expectedHash: history.hash,
      ).fields,
      isNotEmpty,
    );
  });

  test(
    'repeated clearHistory and clearRecentSearches advance clear clocks without reviving old items',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final storeA = await _newStore();
      final storeB = await _newStore();
      final syncA = WebDavSyncController(storeA, nodeId: 'device-a');
      final syncB = WebDavSyncController(storeB, nodeId: 'device-b');
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });
      await syncA.saveConfig(server.config);
      await syncB.saveConfig(server.config);

      await storeA.saveWatch(
        WatchEntry(
          drama: drama('first'),
          episode: 1,
          position: 10,
          duration: 100,
          updatedAt: DateTime.now(),
        ),
      );
      await storeA.rememberSearch('一轮搜索');
      await storeA.clearHistory();
      await storeA.clearRecentSearches();
      await syncA.syncNow();
      await syncB.syncNow();

      final secondDrama = drama('second');
      await storeB.saveWatch(
        WatchEntry(
          drama: secondDrama,
          episode: 2,
          position: 20,
          duration: 100,
          updatedAt: DateTime.now().add(const Duration(seconds: 2)),
        ),
      );
      await storeB.rememberSearch('二轮搜索');
      await syncB.syncNow();
      await syncA.syncNow();
      expect(storeA.history.map((e) => e.drama.id), [secondDrama.id]);
      expect(storeA.recentSearches, ['二轮搜索']);

      await storeA.clearHistory();
      await storeA.clearRecentSearches();
      await syncA.syncNow();
      await syncB.syncNow();
      expect(storeB.history, isEmpty);
      expect(storeB.recentSearches, isEmpty);
    },
  );

  test('weak ETag rejects sync before uploading any orphan chunk', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);
    final store = await _newStore();
    final controller = WebDavSyncController(store);
    addTearDown(controller.dispose);
    await controller.saveConfig(server.config);

    await store.toggleFavorite(drama('1'));
    await controller.syncNow();
    final manifestPath = server.files.keys.singleWhere(
      (key) => key.endsWith('/manifest.json'),
    );
    final previous = server.files[manifestPath]!;
    server.files[manifestPath] = (
      content: previous.content,
      etag: 'W/"weak-etag"',
    );
    server.weakEtag = true;
    final beforePuts = server.putRequests;
    final beforeFileCount = server.files.length;

    await store.toggleFavorite(drama('2'));
    await expectLater(controller.syncNow(), throwsA(isA<WebDavException>()));
    expect(server.putRequests, beforePuts);
    expect(server.files.length, beforeFileCount);
  });

  test(
    'retires replaced chunks and safely deletes them on a subsequent sync',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);
      final store = await _newStore();
      final controller = WebDavSyncController(store);
      addTearDown(controller.dispose);
      await controller.saveConfig(server.config);

      String activeFollowsChunk() {
        final manifestPath = server.files.keys.singleWhere(
          (key) => key.endsWith('/manifest.json'),
        );
        final descriptor = SyncManifest.decode(
          utf8.decode(server.files[manifestPath]!.content),
        ).shards['follows']!;
        return manifestPath.replaceFirst('manifest.json', descriptor.path);
      }

      await store.toggleFavorite(drama('r1'));
      await controller.syncNow();
      final chunk1 = activeFollowsChunk();
      expect(server.files.containsKey(chunk1), isTrue);

      await store.toggleFavorite(drama('r2'));
      await controller.syncNow();
      final chunk2 = activeFollowsChunk();
      expect(chunk2, isNot(chunk1));
      expect(server.files.containsKey(chunk1), isTrue);
      expect(server.files.containsKey(chunk2), isTrue);

      await store.toggleFavorite(drama('r3'));
      await controller.syncNow();
      final chunk3 = activeFollowsChunk();
      expect(chunk3, isNot(chunk2));
      expect(server.deleteRequests, greaterThanOrEqualTo(1));
      expect(server.files.containsKey(chunk1), isFalse);
      expect(server.files.containsKey(chunk2), isTrue);
      expect(server.files.containsKey(chunk3), isTrue);
    },
  );
}
