import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _SearchRepository extends FakeRepository {
  final searchesCancelled = <String>[];
  final suggestionsCancelled = <String>[];

  @override
  Future<void> cancelSearch({String scope = ''}) async {
    searchesCancelled.add(scope);
  }

  @override
  Future<void> cancelSuggestions({String scope = ''}) async {
    suggestionsCancelled.add(scope);
  }
}

class _ExportArchiveFile implements File {
  _ExportArchiveFile({this.onRead, this.onDelete});

  final Future<Uint8List> Function()? onRead;
  final Future<void> Function()? onDelete;
  int reads = 0;
  int deletes = 0;

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    return await onRead?.call() ?? Uint8List.fromList([80, 75, 3, 4]);
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    deletes++;
    await onDelete?.call();
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledNativeWorker implements NativeWorker {
  _ControlledNativeWorker(this.handle);

  final Future<Map<String, dynamic>> Function(Object) handle;

  @override
  Future<Map<String, dynamic>> request(Object body) => handle(body);

  @override
  void close() {}
}

List<Future<Object?> Function()> _requests(
  NativeRepository repository,
  Drama drama,
) {
  final episode = Episode({'id': '1'}, 1);
  return [
    () => repository.catalog(drama.source),
    () => repository.cached(drama.source),
    () => repository.categories(drama.source),
    () => repository.detail(drama),
    () => repository.cover(drama),
    () => repository.resolve(drama, episode),
    () => repository.enqueueDownloads(DramaDetail(drama, [episode]), [episode]),
    () => repository.localPlayback(drama, episode),
  ];
}

Matcher _failure(Object message) => throwsA(
  isA<AppFailure>().having((failure) => failure.message, 'message', message),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('module bundle export is unsupported by default', () async {
    await expectLater(
      FakeRepository().exportModuleBundle(['example']),
      _failure('当前环境不支持导出站源'),
    );
  });

  test(
    'module bundle export forwards IDs and removes the native ZIP',
    () async {
      final directory = await Directory.systemTemp.createTemp('module-export-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/module-bundle-test.zip');
      final bytes = Uint8List.fromList([80, 75, 3, 4, 1, 2, 3]);
      await file.writeAsBytes(bytes);
      final store = await openStore();
      final calls = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          calls.add(jsonDecode(body) as Map<String, dynamic>);
          return {
            'ok': true,
            'data': {'file': file.path},
          };
        },
      )..access = store;
      expect(await repository.exportModuleBundle(['second', 'first']), bytes);
      expect(calls.single['action'], 'exportModuleBundle');
      expect(calls.single['sourceIds'], ['second', 'first']);
      expect(await file.exists(), isFalse);
    },
  );

  test('module bundle export requires an unlocked administrator', () async {
    final viewer = await openStore(viewerPreferences);
    final locked = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
      ]),
    });
    for (final store in [viewer, locked]) {
      var called = false;
      final repository = NativeRepository(
        request: (_) async {
          called = true;
          return {'ok': true};
        },
      )..access = store;
      await expectLater(
        repository.exportModuleBundle(['example']),
        _failure('仅管理员可修改本机资源设置'),
      );
      expect(called, isFalse);
    }
  });

  for (final change in ['epoch', 'viewer', 'lock']) {
    for (final duringRead in [false, true]) {
      test(
        'module bundle export handles $change changes ${duringRead ? 'during' : 'before'} reading',
        () async {
          final directory = await Directory.systemTemp.createTemp(
            'module-export-',
          );
          addTearDown(() => directory.delete(recursive: true));
          final file = File('${directory.path}/module-bundle-test.zip');
          await file.writeAsBytes([80, 75, 3, 4]);
          final store = await openStore({}, (_, _) async => '1' * 64);
          if (change == 'viewer') {
            await store.saveProfile(
              name: '访客',
              sources: ['hongguo'],
              download: false,
            );
          } else if (change == 'lock') {
            await store.saveProfile(
              id: store.profile.id,
              name: '管理员',
              sources: [],
              download: true,
              pin: '123456',
            );
          }
          Future<void> revoke() async {
            if (change == 'lock') {
              store.lock();
            } else {
              final id = change == 'viewer'
                  ? store.profiles.firstWhere((profile) => !profile.admin).id
                  : store.profile.id;
              await store.switchProfile(id);
            }
          }

          final archive = _ExportArchiveFile(
            onRead: () async {
              if (duringRead) await revoke();
              return file.readAsBytes();
            },
            onDelete: () async {
              await file.delete();
            },
          );
          final repository = NativeRepository(
            request: (_) async {
              if (!duringRead) await revoke();
              return {
                'ok': true,
                'data': {'file': file.path},
              };
            },
          )..access = store;
          await expectLater(
            IOOverrides.runZoned(
              () => repository.exportModuleBundle(['example']),
              createFile: (_) => archive,
            ),
            _failure(change == 'epoch' ? '用户已切换，请重新操作' : '仅管理员可修改本机资源设置'),
          );
          expect(archive.reads, duringRead ? 1 : 0);
          expect(archive.deletes, 1);
          expect(await file.exists(), isFalse);
        },
      );
    }
  }

  for (final missing in [false, true]) {
    for (final outcome in ['success', 'read failure', 'revoked']) {
      test(
        'module export tolerates cleanup errors: $outcome, missing=$missing',
        () async {
          final store = await openStore();
          final original = StateError('read failed');
          final bytes = Uint8List.fromList([80, 75, 3, 4]);
          final archive = _ExportArchiveFile(
            onRead: () async {
              if (outcome == 'read failure') throw original;
              return bytes;
            },
            onDelete: () async {
              if (missing) {
                throw const PathNotFoundException(
                  'archive.zip',
                  OSError('missing', 2),
                );
              }
              throw const FileSystemException('cleanup failed');
            },
          );
          final repository = NativeRepository(
            request: (_) async {
              if (outcome == 'revoked') {
                await store.switchProfile(store.profile.id);
              }
              return {
                'ok': true,
                'data': {'file': 'archive.zip'},
              };
            },
          )..access = store;
          final result = IOOverrides.runZoned(
            () => repository.exportModuleBundle(['example']),
            createFile: (_) => archive,
          );
          if (outcome == 'success') {
            expect(await result, bytes);
          } else {
            await expectLater(
              result,
              outcome == 'revoked'
                  ? _failure('用户已切换，请重新操作')
                  : throwsA(same(original)),
            );
          }
          expect(archive.reads, outcome == 'revoked' ? 0 : 1);
          expect(archive.deletes, 1);
        },
      );
    }
  }

  test('module bundle export uses a 190 second native timeout', () async {
    final response = Completer<Map<String, dynamic>>();
    final repository = NativeRepository(request: (_) => response.future);
    final archive = _ExportArchiveFile();
    final timeouts = <Duration>[];
    final result = runZoned(
      () => IOOverrides.runZoned(
        () => repository.exportModuleBundle(['example']),
        createFile: (_) => archive,
      ),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          timeouts.add(duration);
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    response.complete({
      'ok': true,
      'data': {'file': 'archive.zip'},
    });
    expect(await result, [80, 75, 3, 4]);
    expect(timeouts, contains(const Duration(seconds: 190)));
    expect(timeouts, isNot(contains(const Duration(seconds: 70))));
    expect(archive.deletes, 1);
  });

  test('native failures translate prefixed reasons and export limits', () {
    addTearDown(() => applyLanguage('zh'));
    final retryAt = DateTime.utc(2026, 12, 30);
    applyLanguage('en');
    final failure = AppFailure.fromNative({
      'error': 'example：站源文件不完整或已损坏',
      'code': 'module_files',
      'retryAt': retryAt.toIso8601String(),
    });
    expect(failure.message, 'example: Source files are incomplete or damaged');
    expect(failure.code, 'module_files');
    expect(failure.retryAt, retryAt);
    expect(
      AppFailure.fromNative({'error': 'example：模块缺少名称'}).message,
      'example: The source manifest is missing a name',
    );
    expect(
      AppFailure.fromNative({'error': '一次最多导出 400 个站源，请分批导出'}).message,
      'Export up to 400 sources at a time. Split larger selections into batches.',
    );
    expect(
      AppFailure.fromNative({'error': 'example：unknown reason'}).message,
      'example: unknown reason',
    );
    applyLanguage('zh');
    expect(
      AppFailure.fromNative({'error': 'example：站源文件不完整或已损坏'}).message,
      'example：站源文件不完整或已损坏',
    );
  });

  test('module bundle export retains native validation failures', () async {
    final repository = NativeRepository(
      request: (_) async => {'ok': false, 'error': '导出站源标识无效或重复'},
    );
    await expectLater(
      repository.exportModuleBundle(['duplicate', 'duplicate']),
      _failure('导出站源标识无效或重复'),
    );
  });

  test(
    'store patches transmit only the requested delta and flush policy',
    () async {
      final calls = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          calls.add(jsonDecode(body) as Map<String, dynamic>);
          return {'ok': true, 'data': true};
        },
      );
      final files = NativeStorePersistence(repository);
      final item = drama('patch');
      final entry = watching(item).toJson();
      const history = 'users/test/history.json';
      const favorites = 'users/test/favorites.json';
      await files.patchHistory(
        history,
        upsert: [entry],
        deleteIds: {'old'},
        maxEntries: 17,
        flush: false,
      );
      await files.patchFavorites(
        favorites,
        upsertDramas: [item.toJson()],
        upsertStates: {
          item.id: {'knownEpisodes': 80},
        },
        deleteIds: {'old'},
      );
      await files.patchHistory(history, clear: true);
      await files.patchFavorites(favorites, clear: true, flush: false);
      await files.patchLibrary(
        'users/test',
        history: (
          upsert: [entry],
          deleteIds: <String>{},
          clear: false,
          maxEntries: 300,
        ),
        syncMeta: {'historyClearedAt': 77},
      );
      await repository.storeAction('flush');
      expect(calls, [
        {
          'action': 'store',
          'command': 'patch',
          'file': history,
          'patch': {
            'upsert': [entry],
            'deleteIds': ['old'],
            'maxEntries': 17,
          },
          'flush': false,
        },
        {
          'action': 'store',
          'command': 'patch',
          'file': favorites,
          'patch': {
            'upsertDramas': [item.toJson()],
            'upsertStates': {
              item.id: {'knownEpisodes': 80},
            },
            'deleteIds': ['old'],
          },
          'flush': true,
        },
        {
          'action': 'store',
          'command': 'patch',
          'file': history,
          'patch': {'clear': true, 'maxEntries': 300},
          'flush': true,
        },
        {
          'action': 'store',
          'command': 'patch',
          'file': favorites,
          'patch': {'clear': true},
          'flush': false,
        },
        {
          'action': 'store',
          'command': 'patchLibrary',
          'directory': 'users/test',
          'files': {
            'history.json': {
              'upsert': [entry],
              'maxEntries': 300,
            },
            'syncMeta.json': {'historyClearedAt': 77},
          },
        },
        {'action': 'store', 'command': 'flush'},
      ]);
    },
  );

  test(
    'native store fallback and corrupt patch failures reach callers',
    () async {
      final files = NativeStorePersistence(
        NativeRepository(
          request: (body) async {
            if (jsonDecode(body)['command'] == 'read') {
              return {
                'ok': true,
                'data': {'fallback': true, 'value': []},
              };
            }
            return {'ok': false, 'code': 'store_corrupt', 'error': '损坏'};
          },
        ),
      );
      var incomplete = false;
      const file = 'users/test/history.json';
      expect(
        await files.read(file, onFallback: () => incomplete = true),
        isEmpty,
      );
      expect(incomplete, isTrue);
      await expectLater(
        files.patchHistory(file, clear: true),
        throwsFormatException,
      );
    },
  );

  test(
    'download policy and playback activity remain preference-only calls',
    () async {
      final requests = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          requests.add(Map<String, dynamic>.from(jsonDecode(body) as Map));
          return {'ok': true, 'data': <String, dynamic>{}};
        },
      );
      await repository.downloadPolicy(hlsConcurrency: 99, speedLimitKBps: -1);
      await repository.playbackActivity('idle', session: 'session-a');
      expect(requests, [
        {'action': 'downloadPolicy', 'hlsConcurrency': 8, 'speedLimitKBps': 0},
        {
          'action': 'playbackActivity',
          'playbackState': 'idle',
          'playbackSession': 'session-a',
        },
      ]);
    },
  );

  test('只有管理员可查看和清理失效站源下载，普通用户不请求统计', () async {
    final store = await openStore();
    await store.saveProfile(name: '访客', sources: ['hongguo'], download: true);
    final visitor = store.profiles.firstWhere((profile) => !profile.admin);
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        final request = jsonDecode(body) as Map<String, dynamic>;
        requests.add(request);
        return {
          'ok': true,
          'data': {
            'fingerprint': 'same',
            if (request['since'] == '') 'jobs': [],
            'missing': {'legacy': 2},
          },
        };
      },
    )..access = store;
    expect(await repository.downloads(), isEmpty);
    expect(requests.last['includeMissing'], isTrue);
    expect(repository.missingSourceDownloads(), {'legacy': 2});
    await expectLater(
      repository.removeMissingDownloads('legacy', 1),
      throwsA(isA<AppFailure>()),
    );
    await repository.removeMissingDownloads('legacy', 2);
    expect(requests.last['action'], 'removeMissingDownloads');
    expect(requests.last['source'], 'legacy');
    expect(requests.last['expectedCount'], 2);
    await store.switchProfile(visitor.id);
    expect(repository.missingSourceDownloads(), isEmpty);
    await repository.downloads();
    expect(requests.last.containsKey('includeMissing'), isFalse);
    expect(repository.missingSourceDownloads(), isEmpty);
    await expectLater(
      repository.removeMissingDownloads('legacy', 2),
      throwsA(isA<AppFailure>()),
    );
    expect(requests, hasLength(3));
  });

  test('Wi-Fi-only blocks enqueue, resume, retry, and batch resume', () async {
    const channel = MethodChannel('duanju/device');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'networkType' ? 'cellular' : null,
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final store = await openStore();
    await store.setDownloadPreferences(
      const DownloadPreferences(wifiOnly: true),
    );
    final show = drama('wifi');
    final episode = Episode(const {}, 1);
    final id = '${show.id}:1';
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        final request = Map<String, dynamic>.from(jsonDecode(body) as Map);
        requests.add(request);
        if (request['action'] == 'downloads') {
          return {
            'ok': true,
            'data': {
              'jobs': [
                {
                  'id': id,
                  'drama': show.toJson(),
                  'chapter': <String, dynamic>{},
                  'index': 1,
                  'state': 'completed',
                },
              ],
              'fingerprint': 'wifi',
            },
          };
        }
        return {'ok': true, 'data': <String, dynamic>{}};
      },
    )..access = store;
    final expected = '当前为移动网络，已按仅 Wi-Fi 设置暂停下载';
    await expectLater(
      repository.enqueueDownloads(DramaDetail(show, [episode]), [episode]),
      _failure(expected),
    );
    await expectLater(
      repository.controlDownloads('resume', id: id),
      _failure(expected),
    );
    await expectLater(
      repository.controlDownloads('resumeAll'),
      _failure(expected),
    );
    await expectLater(
      repository.controlDownloadBatch('resume', [id]),
      _failure(expected),
    );
    expect(
      requests.where((request) => request['action'] != 'downloads'),
      isEmpty,
    );
  });

  test(
    'cast bridge handles streaming discovery, manual devices, and volume',
    () async {
      final commands = <String>[];
      final repository = NativeRepository(
        request: (body) async {
          final request = jsonDecode(body) as Map;
          commands.add(request['command'] as String);
          switch (request['command']) {
            case 'discoverPoll':
              return {
                'ok': true,
                'data': {
                  'searching': true,
                  'items': [
                    {'id': 'tv', 'name': '客厅电视', 'hasVolume': true},
                  ],
                },
              };
            case 'addDevice':
              return {
                'ok': true,
                'data': {'id': 'manual', 'name': '手动电视', 'hasVolume': false},
              };
            case 'status':
              return {
                'ok': true,
                'data': {
                  'state': 'playing',
                  'positionMs': 1200,
                  'durationMs': 5000,
                  'canVolume': true,
                  'volume': 42,
                  'volumeKnown': true,
                  'muted': true,
                  'mutedKnown': true,
                },
              };
            default:
              return {'ok': true, 'data': <String, dynamic>{}};
          }
        },
      );
      await repository.castDiscoverStart();
      final discovered = await repository.castDiscoverPoll();
      await repository.castDiscoverStop();
      final manual = await repository.castAddDevice('192.168.1.20');
      final status = await repository.castStatus();
      await repository.castSetVolume(67);
      await repository.castSetMute(false);
      expect(discovered.items.single, (
        id: 'tv',
        udn: '',
        name: '客厅电视',
        hasVolume: true,
      ));
      expect(discovered.searching, isTrue);
      expect(manual, (id: 'manual', udn: '', name: '手动电视', hasVolume: false));
      expect(status, (
        state: 'playing',
        transportState: '',
        mode: 'relay',
        vpnWarning: false,
        relTimeValid: true,
        advancedToNext: false,
        trackGeneration: 0,
        position: 1.2,
        duration: 5.0,
        canVolume: true,
        volume: 42,
        volumeKnown: true,
        muted: true,
        mutedKnown: true,
      ));
      final unknownStatusRepo = NativeRepository(
        request: (body) async => {
          'ok': true,
          'data': {
            'state': 'playing',
            'positionMs': 2000,
            'durationMs': 5000,
            'canVolume': true,
            'volume': 0,
            'volumeKnown': false,
            'muted': false,
            'mutedKnown': false,
          },
        },
      );
      final unknownStatus = await unknownStatusRepo.castStatus();
      expect(unknownStatus.volumeKnown, isFalse);
      expect(unknownStatus.mutedKnown, isFalse);
      expect(commands, [
        'discoverStart',
        'discoverPoll',
        'discoverStop',
        'addDevice',
        'status',
        'volume',
        'mute',
      ]);
    },
  );

  test('cast play preserves explicit and default route payloads', () async {
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        requests.add(Map<String, dynamic>.from(jsonDecode(body) as Map));
        return {'ok': true, 'data': <String, dynamic>{}};
      },
    );
    const device = (id: 'tv', udn: '', name: '客厅电视', hasVolume: true);
    final show = drama('cast');
    final episode = Episode({'id': 'chapter'}, 3);
    await repository.castPlay(
      device,
      show,
      episode,
      quality: 720,
      position: 63.25,
      routeIndex: 2,
    );
    await repository.castPlay(device, show, episode);
    expect(requests, [
      {
        'action': 'cast',
        'command': 'play',
        'device': 'tv',
        'drama': show.toJson(),
        'chapter': episode.raw,
        'index': 3,
        'quality': 720,
        'routeIndex': 2,
        'startMs': 63250,
        'relayMode': 'auto',
        'cover': '',
        'durationMs': 0,
      },
      {
        'action': 'cast',
        'command': 'play',
        'device': 'tv',
        'drama': show.toJson(),
        'chapter': episode.raw,
        'index': 3,
        'quality': 0,
        'routeIndex': 0,
        'startMs': 0,
        'relayMode': 'auto',
        'cover': '',
        'durationMs': 0,
      },
    ]);
  });

  test('cast probe trims addresses and preserves UDN identity', () async {
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        requests.add(Map<String, dynamic>.from(jsonDecode(body) as Map));
        return {
          'ok': true,
          'data': {
            'id': 'http://192.168.1.30/device.xml',
            'udn': 'uuid:bedroom',
            'name': '卧室电视',
            'hasVolume': true,
          },
        };
      },
    );
    expect(await repository.castProbeDevice(' 192.168.1.30 '), (
      id: 'http://192.168.1.30/device.xml',
      udn: 'uuid:bedroom',
      name: '卧室电视',
      hasVolume: true,
    ));
    expect(requests.single, {
      'action': 'cast',
      'command': 'probeDevice',
      'url': '192.168.1.30',
    });
  });

  test(
    'cast play and setNext transmit metadata and return negotiated modes',
    () async {
      final requests = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          final input = Map<String, dynamic>.from(jsonDecode(body) as Map);
          requests.add(input);
          return {
            'ok': true,
            'data': input['command'] == 'play'
                ? {'name': '客厅电视', 'mode': 'direct', 'vpnWarning': true}
                : {'supported': true, 'mode': 'relay'},
          };
        },
      );
      const device = (id: 'tv', udn: 'uuid:tv', name: '电视', hasVolume: true);
      final show = drama('cast');
      final episode = Episode({'id': 'chapter'}, 2);
      final played = await repository.castPlay(
        device,
        show,
        episode,
        quality: 1080,
        position: 13.5,
        routeIndex: 1,
        relayMode: 'direct',
        cover: 'https://cover.test/cast.jpg',
        durationMs: 100000,
      );
      final next = await repository.castSetNext(
        device,
        show,
        episode,
        quality: 720,
        routeIndex: 2,
        relayMode: 'relay',
        cover: 'https://cover.test/next.jpg',
        durationMs: 120000,
      );
      expect(played, (name: '客厅电视', mode: 'direct', vpnWarning: true));
      expect(next, (supported: true, mode: 'relay'));
      expect(requests, [
        {
          'action': 'cast',
          'command': 'play',
          'device': 'tv',
          'drama': show.toJson(),
          'chapter': episode.raw,
          'index': 2,
          'quality': 1080,
          'routeIndex': 1,
          'startMs': 13500,
          'relayMode': 'direct',
          'cover': 'https://cover.test/cast.jpg',
          'durationMs': 100000,
        },
        {
          'action': 'cast',
          'command': 'setNext',
          'device': 'tv',
          'drama': show.toJson(),
          'chapter': episode.raw,
          'index': 2,
          'quality': 720,
          'routeIndex': 2,
          'relayMode': 'relay',
          'cover': 'https://cover.test/next.jpg',
          'durationMs': 120000,
        },
      ]);
    },
  );

  test(
    'cast status parses transport validity, mode, VPN and advance fields',
    () async {
      final repository = NativeRepository(
        request: (_) async => {
          'ok': true,
          'data': {
            'state': 'playing',
            'transportState': 'TRANSITIONING',
            'mode': 'direct',
            'vpnWarning': true,
            'relTimeValid': false,
            'advancedToNext': true,
            'trackGeneration': 2,
            'positionMs': 12500,
            'durationMs': 90000,
          },
        },
      );
      final status = await repository.castStatus();
      expect(status.transportState, 'TRANSITIONING');
      expect(status.mode, 'direct');
      expect(status.vpnWarning, isTrue);
      expect(status.relTimeValid, isFalse);
      expect(status.advancedToNext, isTrue);
      expect(status.trackGeneration, 2);
      expect(status.position, 12.5);
      expect(status.duration, 90);
    },
  );

  test(
    'older cast results retain safe defaults for play setNext and status',
    () async {
      final repository = NativeRepository(
        request: (_) async => {'ok': true, 'data': <String, dynamic>{}},
      );
      const device = (id: 'tv', udn: '', name: '电视', hasVolume: false);
      final show = drama('cast');
      final episode = Episode({}, 1);
      expect(await repository.castPlay(device, show, episode), (
        name: '电视',
        mode: 'relay',
        vpnWarning: false,
      ));
      expect(await repository.castSetNext(device, show, episode), (
        supported: false,
        mode: 'relay',
      ));
      final status = await repository.castStatus();
      expect(status.mode, 'relay');
      expect(status.relTimeValid, isTrue);
      expect(status.advancedToNext, isFalse);
      expect(status.trackGeneration, 0);
      expect(status.vpnWarning, isFalse);
      expect(status.transportState, '');
    },
  );

  test('cast setNext enforces the same source permissions as play', () async {
    final store = await openStore(viewerPreferences);
    final requests = <String>[];
    final repository = NativeRepository(
      request: (body) async {
        requests.add(body);
        return {'ok': true, 'data': <String, dynamic>{}};
      },
    )..access = store;
    const device = (id: 'tv', udn: '', name: '电视', hasVolume: false);
    await expectLater(
      repository.castSetNext(
        device,
        drama('cast', source: 'unknown'),
        Episode({}, 1),
      ),
      _failure('当前版本不包含此站源'),
    );
    expect(requests, isEmpty);
  });

  test(
    'health checks send only enabled permitted IDs and parse native results',
    () async {
      installSourceFixture();
      final previous = SourceSite.allValues;
      addTearDown(() => SourceSite.install(previous));
      SourceSite.install([
        const SourceSite('hongguo', '红果', ''),
        const SourceSite('disabled', '停用', ''),
      ]);
      final store = await openStore();
      await store.setSourceEnabled('disabled', false);
      final requests = <Map>[];
      final repository = NativeRepository(
        request: (body) async {
          requests.add(jsonDecode(body) as Map);
          return {
            'ok': true,
            'data': {
              'items': [
                {
                  'id': 'hongguo',
                  'status': 'healthy',
                  'latencyMs': 48,
                  'checkedAt': 1700000000000,
                },
              ],
            },
          };
        },
      )..access = store;
      final results = await repository.checkSourceHealth([
        'hongguo',
        'disabled',
        'unknown',
      ]);
      expect(requests.single['action'], 'checkSourceHealth');
      expect(requests.single['sourceIds'], ['hongguo']);
      expect(results.single.latencyMs, 48);
      expect(results.single.checkedAt.millisecondsSinceEpoch, 1700000000000);
      expect(await repository.checkSourceHealth(['disabled']), isEmpty);
      expect(requests, hasLength(1));
    },
  );

  test('native worker pool caps active workers and queues requests', () async {
    var spawned = 0;
    var active = 0;
    var peak = 0;
    final pending = <String, Completer<Map<String, dynamic>>>{};
    final pool = NativeWorkerPool(
      maxActive: 2,
      spawn: () async {
        spawned++;
        return _ControlledNativeWorker((body) {
          active++;
          if (active > peak) peak = active;
          final reply = pending[body as String] =
              Completer<Map<String, dynamic>>();
          return reply.future.whenComplete(() => active--);
        });
      },
    );
    final results = [
      pool.request('one'),
      pool.request('two'),
      pool.request('three'),
      pool.request('four'),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(pool.activeWorkerCount, 2);
    expect(pool.queuedRequestCount, 2);
    expect(spawned, 2);
    expect(pending.keys.toSet(), {'one', 'two'});

    pending.remove('one')!.complete({'value': 'one'});
    expect(await results[0], {'value': 'one'});
    await Future<void>.delayed(Duration.zero);
    expect(pending.keys.toSet(), {'two', 'three'});
    expect(pool.queuedRequestCount, 1);

    pending.remove('two')!.complete({'value': 'two'});
    expect(await results[1], {'value': 'two'});
    await Future<void>.delayed(Duration.zero);
    expect(pending.keys.toSet(), {'three', 'four'});
    expect(pool.queuedRequestCount, 0);

    pending.remove('three')!.complete({'value': 'three'});
    pending.remove('four')!.complete({'value': 'four'});
    expect(await results[2], {'value': 'three'});
    expect(await results[3], {'value': 'four'});
    expect(peak, 2);
    expect(spawned, 2);
    expect(pool.activeWorkerCount, lessThanOrEqualTo(2));
  });

  test('incognito cover cache evicts by bytes in LRU order', () async {
    final store = await openStore();
    await store.setIncognitoBrowse('all');
    final encoded = base64Encode(List<int>.filled(9 * 1024 * 1024, 0));
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        if (input['action'] == 'cover') {
          return {
            'ok': true,
            'data': {'bytes': encoded},
          };
        }
        return {'ok': true, 'data': true};
      },
    )..access = store;
    await repository.syncIncognito('all', clear: true);
    final first = drama('memory-cover-1');
    final second = drama('memory-cover-2');
    final third = drama('memory-cover-3');
    await repository.cover(first);
    await repository.cover(second);
    expect(repository.cachedCover(first), isNotNull);
    await repository.cover(third);
    expect(repository.cachedCover(first), isNotNull);
    expect(repository.cachedCover(second), isNull);
    expect(repository.cachedCover(third), isNotNull);
    repository.clearMemoryCovers();
    expect(repository.cachedCover(first), isNull);
    expect(repository.coverCached(third), isFalse);
    await repository.syncIncognito('off', clear: true);
  });

  test(
    'clearing memory covers discards an in-flight incognito cover',
    () async {
      final store = await openStore();
      await store.setIncognitoBrowse('all');
      final requested = Completer<void>();
      final reply = Completer<Map<String, dynamic>>();
      final bytes = base64Encode([1, 2, 3]);
      var requests = 0;
      final repository = NativeRepository(
        request: (body) async {
          final input = jsonDecode(body) as Map<String, dynamic>;
          if (input['action'] != 'cover') return {'ok': true, 'data': true};
          if (++requests == 1) {
            requested.complete();
            return reply.future;
          }
          return {
            'ok': true,
            'data': {'bytes': bytes},
          };
        },
      )..access = store;
      final item = drama('cleared-in-flight');
      final pending = repository.cover(item);
      final discarded = expectLater(pending, throwsA(isA<AppFailure>()));
      await requested.future;
      repository.clearMemoryCovers();
      reply.complete({
        'ok': true,
        'data': {'bytes': bytes},
      });
      await discarded;
      expect(repository.cachedCover(item), isNull);
      await repository.cover(item);
      expect(requests, 2);
      expect(repository.cachedCover(item), isNotNull);
      repository.clearMemoryCovers();
    },
  );

  testWidgets('空闲搜索页输入空格不取消请求，清空正在防抖的联想才取消本页请求', (tester) async {
    final store = await openStore();
    final repository = _SearchRepository();
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          home: SearchPage(store: store, source: SourceSite.byId('hongguo')),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '   ');
    expect(repository.searchesCancelled, isEmpty);
    expect(repository.suggestionsCancelled, isEmpty);
    await tester.enterText(field, '电影');
    await tester.enterText(field, '');
    expect(repository.searchesCancelled.single, isNotEmpty);
    expect(repository.suggestionsCancelled, repository.searchesCancelled);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test(
    'search cancellation only targets active query sessions and their current sequence',
    () async {
      final previous = SourceSite.allValues;
      addTearDown(() => SourceSite.install(previous));
      SourceSite.install([
        for (final id in ['alpha-one', 'beta', 'other-search'])
          SourceSite(id, id, '', available: true),
      ]);
      final pending = <int, Completer<Map<String, dynamic>>>{};
      final sessions = <int, String>{};
      final cancelled = <int>[];
      final repository = NativeRepository(
        request: (body) async {
          final input = jsonDecode(body) as Map<String, dynamic>;
          final sequence = input['sequence'] as int;
          final session = input['session'] as String;
          if (input['action'] == 'cancelRead') {
            expect(session, sessions[sequence]);
            cancelled.add(sequence);
            return {'ok': true};
          }
          sessions[sequence] = session;
          final reply = pending[sequence] = Completer<Map<String, dynamic>>();
          return reply.future;
        },
      );
      final first = repository.catalog('alpha-one', query: 'a');
      final requests = [
        repository.catalog('alpha-one', query: 'b'),
        repository.catalog('beta', query: 'b'),
        repository.catalog('alpha-one'),
        repository.catalog('beta', lane: 'ahead'),
        repository.catalog('other-search'),
        repository.suggestions('alpha-one', 'b'),
      ];
      const reply = {
        'ok': true,
        'data': {'items': []},
      };
      pending.remove(1)!.complete(reply);
      await first;
      expect(sessions[2], endsWith(':catalog-alpha-one-search'));
      expect(sessions[3], endsWith(':catalog-beta-search'));
      await repository.cancelSearch();
      expect(cancelled, [2, 3]);
      await repository.cancelSuggestions();
      expect(cancelled, [2, 3, 7]);
      for (final request in pending.values) {
        request.complete(reply);
      }
      await Future.wait(requests);
      await repository.cancelSearch();
      await repository.cancelSuggestions();
      expect(cancelled, [2, 3, 7]);
    },
  );

  test('两个搜索页同时请求同一站源时各自取消搜索和联想', () async {
    final previous = SourceSite.allValues;
    addTearDown(() => SourceSite.install(previous));
    const site = SourceSite('alpha', 'Alpha', '', available: true);
    SourceSite.install([
      site,
      const SourceSite('beta', 'Beta', '', available: true),
    ]);
    final pending = Completer<Map<String, dynamic>>();
    final sessions = <int, String>{};
    final cancelled = <int>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        final sequence = input['sequence'] as int;
        final session = input['session'] as String;
        if (input['action'] == 'cancelRead') {
          expect(session, sessions[sequence]);
          cancelled.add(sequence);
          return {'ok': true};
        }
        sessions[sequence] = session;
        return pending.future;
      },
    );
    final requests = [
      SourceCatalog(repository, site).search('电影', scope: '1'),
      repository.catalog('alpha', query: '电影', searchScope: '10'),
      repository.catalog('beta', query: '电影', searchScope: '1'),
      repository.suggestions('alpha', '电', scope: '1'),
      repository.suggestions('alpha', '电', scope: '10'),
      repository.catalog('alpha'),
    ];
    expect(sessions.values.toSet(), hasLength(6));
    await repository.cancelSearch(scope: '1');
    expect(cancelled, [1, 3]);
    await repository.cancelSuggestions(scope: '10');
    expect(cancelled, [1, 3, 5]);
    await repository.cancelSearch(scope: '10');
    await repository.cancelSuggestions(scope: '1');
    expect(cancelled, [1, 3, 5, 2, 4]);
    pending.complete({
      'ok': true,
      'data': {'items': []},
    });
    await Future.wait(requests);
    await repository.cancelSearch(scope: '1');
    await repository.cancelSuggestions(scope: '10');
    expect(cancelled, hasLength(5));
  });

  test('native rate limits retain the retry instant and error details', () {
    final failure = AppFailure.fromNative({
      'ok': false,
      'error': '站源限流',
      'code': 'source_blocked',
      'retryAt': '2026-12-01T08:00:01.123456789+08:00',
    });
    expect(failure.message, '站源限流');
    expect(failure.code, 'source_blocked');
    expect(failure.retryAt, DateTime.utc(2026, 12, 1, 0, 0, 1, 123, 456));
    for (final response in <Map<String, dynamic>>[
      {'error': '旧版核心错误'},
      {'retryAt': 'invalid'},
    ]) {
      expect(AppFailure.fromNative(response).retryAt, isNull);
    }
  });

  test('sources outside this edition never reach the native core', () async {
    final repository = NativeRepository(background: true);
    for (final source in [
      ...SourceSite.allValues
          .where((site) => !SourceSite.isAvailable(site.id))
          .map((site) => site.id),
      'unknown',
    ]) {
      for (final request in _requests(repository, drama('1', source: source))) {
        await expectLater(request(), _failure('当前版本不包含此站源'));
      }
    }
  });

  test('a user without the source or downloads is stopped first', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
        const LocalProfile(
          id: 'viewer',
          name: '只看红果',
          sources: ['hongguo'],
          download: false,
        ).toJson(),
      ]),
      'activeProfile': 'viewer',
    });
    final repository = NativeRepository()..access = store;
    expect(repository.supportsDownloads, isFalse);

    final denied = drama('2', source: 'huangdou');
    for (final request in _requests(repository, denied)) {
      await expectLater(
        request(),
        _failure(allSourcesEnabled ? '当前用户没有此操作权限' : '当前版本不包含此站源'),
      );
    }
    final allowed = drama('1');
    final episode = Episode({'id': '1'}, 1);
    for (final request in [
      () => repository.enqueueDownloads(DramaDetail(allowed, [episode]), [
        episode,
      ]),
      () => repository.localPlayback(allowed, episode),
    ]) {
      await expectLater(request(), _failure('当前用户没有此操作权限'));
    }
    await expectLater(repository.downloads(), _failure('当前用户仅支持在线观看'));
  });

  test('a locked administrator is stopped before any request', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
      ]),
    });
    expect(store.locked, isTrue);
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        requests.add(Map<String, dynamic>.from(jsonDecode(body) as Map));
        return {'ok': true, 'data': <String, dynamic>{}};
      },
    )..access = store;
    await expectLater(repository.catalog('hongguo'), _failure('请先解锁当前用户'));
    await expectLater(repository.castDiscoverStart(), _failure('请先解锁当前用户'));
    await expectLater(
      repository.castPlay(
        (id: 'tv', udn: '', name: '电视', hasVolume: false),
        drama('cast'),
        Episode(const {}, 1),
        routeIndex: 2,
      ),
      _failure('请先解锁当前用户'),
    );
    await expectLater(
      repository.castProbeDevice('192.168.1.20'),
      _failure('请先解锁当前用户'),
    );
    await expectLater(
      repository.castSetNext(
        (id: 'tv', udn: '', name: '电视', hasVolume: false),
        drama('cast'),
        Episode({}, 1),
      ),
      _failure('请先解锁当前用户'),
    );
    expect(requests, isEmpty);
    await repository.castDiscoverStop();
    await repository.castControl('stop');
    expect(requests, [
      {'action': 'cast', 'command': 'discoverStop', 'incognito': 'off'},
      {'action': 'cast', 'command': 'stop', 'startMs': 0, 'incognito': 'off'},
    ]);
  });

  test('unsupported seasons are skipped before the native request', () async {
    final previous = SourceSite.allValues;
    addTearDown(() => SourceSite.install(previous));
    SourceSite.install([
      const SourceSite('hongguo', '红果', '', available: true, seasons: false),
    ]);

    expect(await NativeRepository().seasons(drama('1')), isEmpty);
  });

  test('未声明滑块的游客站源直接注册，已注册时使用同一设备登录', () async {
    const id = '0123456789abcdef0123456789abcdef';
    for (final exists in [false, true]) {
      final commands = <String>[];
      final repository = NativeRepository(
        request: (body) async {
          final input = jsonDecode(body) as Map<String, dynamic>;
          if (input['action'] == 'installId') {
            return {
              'ok': true,
              'data': {'id': id},
            };
          }
          expect(input['action'], 'sourceAccount');
          final command = input['command'] as String? ?? '';
          commands.add(command);
          if (command.isEmpty) {
            return {
              'ok': true,
              'data': {'guest': true},
            };
          }
          expect(input['account'], {'identifier': id, 'password': id});
          if (exists && command == 'register') {
            return {'ok': false, 'error': '账号已存在'};
          }
          return {
            'ok': true,
            'data': {'loggedIn': true},
          };
        },
      );
      final result = await repository.ensureGuestSourceAccount('sorani');
      expect(result.loggedIn, isTrue);
      expect(commands, ['', 'register', if (exists) 'login']);
    }
  });

  test('声明滑块的站源仍需先取得验证信息', () async {
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        if (input['action'] == 'installId') {
          return {
            'ok': true,
            'data': {'id': '1' * 32},
          };
        }
        if (input['command'] == null) {
          return {
            'ok': true,
            'data': {'guest': true, 'captcha': 'slider'},
          };
        }
        expect(input['command'], 'captcha');
        expect(input['account'], {'scene': 'register'});
        return {'ok': false, 'error': '请完成安全验证'};
      },
    );
    await expectLater(
      repository.ensureGuestSourceAccount('sorani'),
      _failure('请完成安全验证'),
    );
  });

  test('a user without browse permission cannot explore or search', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
        const LocalProfile(
          id: 'child',
          name: '孩子',
          sources: ['hongguo'],
          download: false,
          browse: false,
        ).toJson(),
      ]),
      'activeProfile': 'child',
    });
    final repository = NativeRepository()..access = store;
    expect(await repository.rankingBoards(), isEmpty);
    const board = RankingBoard(id: 'hot', source: 'hongguo', name: '热播榜');
    for (final request in [
      () => repository.catalog('hongguo'),
      () => repository.catalog('hongguo', query: '测试'),
      () => repository.cached('hongguo'),
      () => repository.categories('hongguo'),
      () => repository.recommendations('hongguo', '全部'),
      () => repository.cachedRecommendations('hongguo', 'find_drama'),
      () => repository.suggestions('hongguo', '测试'),
      () => repository.rankings(board),
    ]) {
      await expectLater(request(), _failure('当前用户没有此操作权限'));
    }
    for (final request in [
      () => repository.sourceAccountCaptcha('sorani'),
      () => repository.sourceAccountLogin('sorani', {'identifier': 'u'}),
      () => repository.sourceAccountLogout('sorani'),
      () => repository.ensureGuestSourceAccount('sorani'),
    ]) {
      await expectLater(request(), _failure('仅管理员可登录或退出站源账号'));
    }
  });
}
