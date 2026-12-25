import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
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
  bool conflictNextPut = false;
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
        final etag = '"v${++_rev}"';
        files[reqPath] = (content: content, etag: etag);
        request.response
          ..statusCode = HttpStatus.created
          ..headers.set(HttpHeaders.etagHeader, etag);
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

  @override
  Future<String> loadWebDavCredential() async => credential;

  @override
  Future<void> saveWebDavCredential(String value) async {
    savedCredentials.add(value);
    credential = value;
  }
}

Future<LocalStore> _newStore() => openStore(const {}, null, temporaryFiles());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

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
}
