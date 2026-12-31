import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/cast_session.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/media_controls.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

const _device = (
  id: 'http://192.168.1.20/device.xml',
  udn: 'uuid:living-room',
  name: '客厅电视',
  hasVolume: true,
);

CastStatus _status({
  String state = 'playing',
  String transportState = 'PLAYING',
  String mode = 'relay',
  bool vpnWarning = false,
  bool relTimeValid = true,
  bool advancedToNext = false,
  int trackGeneration = 0,
  double position = 30,
  double duration = 100,
  bool canVolume = true,
  int volume = 40,
  bool volumeKnown = true,
  bool muted = false,
  bool mutedKnown = true,
}) => (
  state: state,
  transportState: transportState,
  mode: mode,
  vpnWarning: vpnWarning,
  relTimeValid: relTimeValid,
  advancedToNext: advancedToNext,
  trackGeneration: trackGeneration,
  position: position,
  duration: duration,
  canVolume: canVolume,
  volume: volume,
  volumeKnown: volumeKnown,
  muted: muted,
  mutedKnown: mutedKnown,
);

typedef _Play = ({
  CastDevice device,
  int episode,
  int quality,
  double position,
  int routeIndex,
  String relayMode,
  String cover,
  int durationMs,
});

class _CastRepository extends FakeRepository {
  final plays = <_Play>[];
  final next = <_Play>[];
  final castControls = <({String command, double position})>[];
  final volumes = <int>[];
  final mutes = <bool>[];
  final events = <String>[];
  CastStatus status = _status();
  bool nextSupported = true;
  int statusCalls = 0;
  Future<CastPlayResult> Function(_Play request)? onPlay;
  Future<CastStatus> Function()? onStatus;
  Future<CastNextResult> Function()? onNext;
  Future<void> Function(int value)? onVolume;
  Future<void> Function(String command)? onControl;

  @override
  Future<CastPlayResult> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async {
    final request = (
      device: device,
      episode: episode.number,
      quality: quality,
      position: position,
      routeIndex: routeIndex,
      relayMode: relayMode,
      cover: cover,
      durationMs: durationMs,
    );
    plays.add(request);
    events.add('play:${episode.number}:begin');
    final result =
        await onPlay?.call(request) ??
        (
          name: device.name,
          mode: relayMode == 'direct' ? 'direct' : 'relay',
          vpnWarning: false,
        );
    events.add('play:${episode.number}:end');
    return result;
  }

  @override
  Future<CastNextResult> castSetNext(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async {
    next.add((
      device: device,
      episode: episode.number,
      quality: quality,
      position: 0,
      routeIndex: routeIndex,
      relayMode: relayMode,
      cover: cover,
      durationMs: durationMs,
    ));
    return await onNext?.call() ?? (supported: nextSupported, mode: 'relay');
  }

  @override
  Future<CastStatus> castStatus() async {
    statusCalls++;
    return await onStatus?.call() ?? status;
  }

  @override
  Future<void> castControl(String command, {double position = 0}) async {
    castControls.add((command: command, position: position));
    events.add(command);
    await onControl?.call(command);
  }

  @override
  Future<void> castSetVolume(int volume) async {
    volumes.add(volume);
    await onVolume?.call(volume);
  }

  @override
  Future<void> castSetMute(bool muted) async => mutes.add(muted);
}

DramaDetail _detail({int count = 3}) => DramaDetail(
  const Drama(
    id: 'hongguo:cast',
    source: 'hongguo',
    title: '测试投屏剧',
    cover: 'https://cover.test/cast.jpg',
  ),
  [
    for (var i = 0; i < count; i++)
      Episode({'id': 'episode-${i + 1}', 'currentEpisode': i + 1}, i + 1),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const mediaChannel = MethodChannel('duanju/media');
  final mediaCalls = <MethodCall>[];
  final deviceCalls = <String>[];
  var batteryIgnored = false;
  var notificationGranted = false;
  late DateTime now;

  setUp(() {
    installSourceFixture();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    now = DateTime(2026, 12, 30, 12);
    batteryIgnored = false;
    notificationGranted = false;
    mediaCalls.clear();
    deviceCalls.clear();
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      mediaCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
      deviceCalls.add(call.method);
      return switch (call.method) {
        'isIgnoringBatteryOptimizations' => batteryIgnored,
        'hasNotificationPermission' => notificationGranted,
        'requestNotificationPermission' => false,
        _ => null,
      };
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(AppDevice.channel, null);
  });

  Future<
    ({
      CastSessionController controller,
      _CastRepository repository,
      LocalStore store,
    })
  >
  create({
    LocalStore? store,
    _CastRepository? repository,
    DramaDetail? detail,
    double position = 0,
    bool incognito = false,
    bool sleepAtEpisodeEnd = false,
    String? relayMode,
  }) async {
    final local = store ?? await openStore();
    final native = repository ?? _CastRepository();
    final controller = CastSessionController(
      now: () => now,
      pollInterval: const Duration(hours: 1),
    );
    addTearDown(() async {
      await controller.stop();
      controller.dispose();
    });
    await controller.start(
      repository: native,
      store: local,
      detail: detail ?? _detail(),
      device: _device,
      position: position,
      incognito: incognito,
      quality: 1080,
      qualities: const [1080, 720],
      routeCount: 3,
      relayMode: relayMode,
      sleepAtEpisodeEnd: sleepAtEpisodeEnd,
    );
    await pumpEventQueue();
    return (controller: controller, repository: native, store: local);
  }

  Future<void> command(String command, {int? volume, int? positionMs}) async {
    final done = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      mediaChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('command', {
          'command': command,
          'volume': ?volume,
          'positionMs': ?positionMs,
        }),
      ),
      (_) => done.complete(),
    );
    await done.future;
    await pumpEventQueue();
  }

  Map<Object?, Object?> getMedia() => Map<Object?, Object?>.from(
    mediaCalls.lastWhere((call) => call.method == 'update').arguments as Map,
  );

  test(
    'start keeps independent context, remembers the device and publishes remote media',
    () async {
      final context = await create();
      final controller = context.controller;
      expect(controller.active, isTrue);
      expect(controller.started, isTrue);
      expect(controller.busy, isFalse);
      expect(controller.repository, same(context.repository));
      expect(controller.store, same(context.store));
      expect(controller.currentEpisode.number, 1);
      expect(controller.hasPrevious, isFalse);
      expect(controller.hasNext, isTrue);
      expect(context.store.savedCastDevices.single.toCastDevice(), _device);
      expect(context.repository.plays.single.cover, _detail().drama.cover);
      expect(controller.batteryOptimizationIgnored, isFalse);
      expect(
        deviceCalls.where(
          (method) => method == 'requestNotificationPermission',
        ),
        hasLength(1),
      );
      expect(
        getMedia(),
        allOf(
          containsPair('remote', true),
          containsPair('keepAliveAudio', true),
        ),
      );
    },
  );

  test(
    'advancedToNext advances without replay and saves completed previous history',
    () async {
      final context = await create();
      context.repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      expect(context.repository.next.single.episode, 2);
      expect(context.repository.next.single.quality, 1080);
      context.repository.status = _status(position: 1, advancedToNext: true);
      await context.controller.poll();
      expect(context.controller.index, 1);
      expect(context.controller.syncedIndex, 1);
      expect(context.controller.syncedPosition, 0);
      expect(context.controller.position, 0);
      expect(context.controller.started, isTrue);
      expect(context.repository.plays, hasLength(1));
      expect(context.store.history.single.episode, 1);
      expect(context.store.history.single.position, 100);
      expect(context.store.history.single.finished, isTrue);
      expect(getMedia()['subtitle'], contains('第2集'));
    },
  );

  test('invalid relative time preserves the last confirmed position', () async {
    final context = await create();
    context.repository.status = _status(position: 48);
    await context.controller.poll();
    context.repository.status = _status(position: 0, relTimeValid: false);
    await context.controller.poll();
    expect(context.controller.position, 48);
    expect(context.controller.syncedPosition, 48);
  });

  test(
    'episode skip overrides series rules and explicit resume positions are retained',
    () async {
      final store = await openStore();
      final detail = _detail();
      await store.setPlaybackPreferences(
        PlaybackPreferences(
          autoSkip: true,
          skipRules: {
            jsonEncode([detail.drama.source, detail.drama.id]): const SkipRule(
              introSeconds: 8,
            ),
            jsonEncode([detail.drama.source, detail.drama.id, 'episode-1']):
                const SkipRule(introSeconds: 12),
          },
        ),
      );
      final context = await create(store: store, detail: detail);
      expect(context.repository.plays.single.position, 12);
      await context.controller.playEpisode(1);
      expect(context.repository.plays.last.position, 8);
      await context.controller.playEpisode(0, position: 42);
      expect(context.repository.plays.last.position, 42);
    },
  );

  test(
    'source intro and outro skip advance without preparing setNext',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoSkip: true),
      );
      final show = _detail();
      final detail = DramaDetail(show.drama, [
        Episode({'id': 'one', 'introSeconds': 7, 'outroSeconds': 10}, 1),
        Episode({'id': 'two', 'introSeconds': 5}, 2),
      ]);
      final context = await create(store: store, detail: detail);
      expect(context.repository.plays.single.position, 7);
      now = now.add(const Duration(seconds: 4));
      context.repository.status = _status(position: 82);
      await context.controller.poll();
      expect(context.repository.next, isEmpty);
      context.repository.status = _status(position: 91);
      await context.controller.poll();
      expect(context.controller.index, 1);
      expect(context.repository.plays.last.position, 5);
      expect(context.store.history.single.position, 100);
    },
  );

  test('disabled autoSkip ignores saved and source rules', () async {
    final context = await create(
      detail: DramaDetail(_detail().drama, [
        Episode({'introSeconds': 9, 'outroSeconds': 10}, 1),
        Episode({}, 2),
      ]),
    );
    expect(context.repository.plays.single.position, 0);
    context.repository.status = _status(position: 91);
    await context.controller.poll();
    expect(context.controller.index, 0);
  });

  test('short episodes do not prematurely skip an oversized outro', () async {
    final store = await openStore();
    await store.setPlaybackPreferences(
      const PlaybackPreferences(autoSkip: true),
    );
    final context = await create(
      store: store,
      detail: DramaDetail(_detail().drama, [
        Episode({'outroSeconds': 10}, 1),
        Episode({}, 2),
      ]),
    );
    context.repository.status = _status(position: 10, duration: 14);
    await context.controller.poll();
    expect(context.repository.plays, hasLength(1));
  });

  test(
    'setNext is requested once per play version and unsupported devices fall back',
    () async {
      final repository = _CastRepository()..nextSupported = false;
      final context = await create(repository: repository);
      repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      await context.controller.poll();
      expect(repository.next, hasLength(1));
      repository.status = _status(state: 'stopped', position: 99);
      await context.controller.poll();
      expect(context.controller.index, 1);
      now = now.add(const Duration(seconds: 4));
      repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      expect(repository.next, hasLength(1));
      expect(repository.plays, hasLength(2));
    },
  );

  test('failed setNext is not repeated for the current track', () async {
    final repository = _CastRepository()
      ..onNext = () async => throw StateError('setNext failed');
    final context = await create(repository: repository);
    repository.status = _status(position: 82);
    await context.controller.poll();
    await pumpEventQueue();
    await context.controller.poll();
    expect(repository.next, hasLength(1));
    expect(context.controller.error, isNull);
    repository.status = _status(state: 'stopped', position: 99);
    await context.controller.poll();
    expect(context.controller.index, 1);
  });

  test(
    'single episode looping queues the same episode and restarts when unsupported',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(loop: PlaybackLoop.episode),
      );
      final repository = _CastRepository()..nextSupported = false;
      final context = await create(
        store: store,
        repository: repository,
        detail: _detail(count: 1),
      );
      repository.status = _status(position: 84);
      await context.controller.poll();
      await pumpEventQueue();
      expect(repository.next.single.episode, 1);
      repository.status = _status(state: 'stopped', position: 99);
      await context.controller.poll();
      expect(repository.plays.map((play) => play.episode), [1, 1]);
      expect(repository.plays.last.position, 0);
    },
  );

  test(
    'sleep at episode end prevents queuing and stops the complete session',
    () async {
      final context = await create(sleepAtEpisodeEnd: true);
      context.repository.status = _status(position: 86);
      await context.controller.poll();
      expect(context.repository.next, isEmpty);
      context.repository.status = _status(state: 'stopped', position: 99);
      await context.controller.poll();
      expect(context.controller.active, isFalse);
      expect(context.repository.castControls.last.command, 'stop');
      expect(context.repository.plays, hasLength(1));
      expect(context.store.history.single.finished, isTrue);
    },
  );

  test('NO_MEDIA_PRESENT near the end is treated as completion', () async {
    final context = await create();
    context.repository.status = _status(position: 96);
    await context.controller.poll();
    context.repository.status = _status(
      state: 'stopped',
      transportState: 'NO_MEDIA_PRESENT',
      position: 0,
      relTimeValid: false,
    );
    await context.controller.poll();
    expect(context.controller.index, 1);
    expect(context.repository.plays.last.episode, 2);
    expect(context.store.history.single.finished, isTrue);
  });

  test(
    'NO_MEDIA_PRESENT in the middle recovers without falsely completing history',
    () async {
      final context = await create();
      context.repository.status = _status(position: 38);
      await context.controller.poll();
      context.repository.status = _status(
        state: 'stopped',
        transportState: 'NO_MEDIA_PRESENT',
        position: 0,
        relTimeValid: false,
      );
      await context.controller.poll();
      await pumpEventQueue();
      expect(context.controller.index, 0);
      expect(context.repository.plays, hasLength(2));
      expect(context.repository.plays.last.position, 38);
      expect(context.store.history.single.position, 38);
      expect(context.store.history.single.finished, isFalse);
    },
  );

  test(
    'NO_MEDIA_PRESENT with unknown duration still falls back to completion',
    () async {
      final context = await create();
      context.repository.status = _status(position: 30, duration: 0);
      await context.controller.poll();
      context.repository.status = _status(
        state: 'stopped',
        transportState: 'NO_MEDIA_PRESENT',
        position: 0,
        duration: 0,
        relTimeValid: false,
      );
      await context.controller.poll();
      expect(context.controller.index, 1);
    },
  );

  test(
    'an offline old renderer never blocks switching to a new device',
    () async {
      final context = await create();
      await context.controller.poll();
      context.repository.onControl = (_) async =>
          throw StateError('old TV offline');
      const other = (
        id: 'other-tv',
        udn: 'uuid:other',
        name: '新电视',
        hasVolume: true,
      );
      await context.controller.switchDevice(other);
      expect(context.controller.device, other);
      expect(context.repository.plays.last.device, other);
      expect(context.repository.plays.last.position, 30);
      expect(context.controller.started, isTrue);
      expect(context.controller.error, isNull);
    },
  );

  test(
    'relay strategy changes with a prepared next track repush exactly once',
    () async {
      final context = await create();
      context.repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      expect(context.repository.next, hasLength(1));
      final count = context.repository.plays.length;
      await context.controller.setRelayMode('direct');
      await pumpEventQueue();
      expect(context.repository.plays, hasLength(count + 1));
      expect(context.repository.plays.last.position, 82);
      expect(context.repository.plays.last.relayMode, 'direct');
      expect(context.store.castRelayMode, 'direct');
    },
  );

  test(
    'unchanged position near the end completes after three seconds',
    () async {
      final context = await create(
        repository: _CastRepository()..nextSupported = false,
      );
      context.repository.status = _status(position: 96);
      await context.controller.poll();
      now = now.add(const Duration(seconds: 2));
      await context.controller.poll();
      expect(context.controller.index, 0);
      now = now.add(const Duration(seconds: 1));
      await context.controller.poll();
      expect(context.controller.index, 1);
    },
  );

  test(
    'paused or invalid-time polls do not trigger frozen-tail completion',
    () async {
      final context = await create();
      context.repository.status = _status(position: 96);
      await context.controller.poll();
      context.repository.status = _status(state: 'paused', position: 96);
      now = now.add(const Duration(seconds: 5));
      await context.controller.poll();
      expect(context.controller.index, 0);
      context.repository.status = _status(position: 0, relTimeValid: false);
      now = now.add(const Duration(seconds: 5));
      await context.controller.poll();
      expect(context.controller.index, 0);
      expect(context.controller.position, 96);
    },
  );

  test('three poll failures recover once at the confirmed position', () async {
    final context = await create();
    context.repository.status = _status(position: 46);
    await context.controller.poll();
    context.repository.onStatus = () async => throw StateError('network down');
    await context.controller.poll();
    await context.controller.poll();
    expect(context.repository.plays, hasLength(1));
    await context.controller.poll();
    expect(context.repository.plays, hasLength(2));
    expect(context.repository.plays.last.position, 46);
    expect(context.controller.error, isNull);
    now = now.add(const Duration(seconds: 20));
    await context.controller.poll();
    await context.controller.poll();
    await context.controller.poll();
    expect(context.repository.plays, hasLength(2));
    expect(context.controller.error, contains('network down'));
  });

  test(
    'unexpected stop recovers while explicit pause never resumes the TV',
    () async {
      final context = await create();
      context.repository.status = _status(position: 35);
      await context.controller.poll();
      await context.controller.setPlaying(false);
      context.repository.status = _status(state: 'stopped', position: 35);
      await context.controller.poll();
      expect(context.repository.plays, hasLength(1));
      await context.controller.setPlaying(true);
      await context.controller.poll();
      expect(context.repository.plays, hasLength(2));
      expect(context.repository.plays.last.position, 35);
    },
  );

  test(
    'automatic recovery is spaced at least fifteen seconds across episodes',
    () async {
      final context = await create();
      await context.controller.poll();
      context.repository.status = _status(state: 'stopped', position: 30);
      await context.controller.poll();
      expect(context.repository.plays, hasLength(2));
      await context.controller.playEpisode(1);
      context.repository.status = _status(position: 25);
      await context.controller.poll();
      context.repository.status = _status(state: 'stopped', position: 25);
      now = now.add(const Duration(seconds: 14));
      await context.controller.poll();
      expect(context.repository.plays, hasLength(3));
      now = now.add(const Duration(seconds: 1));
      await context.controller.poll();
      expect(context.repository.plays, hasLength(4));
      expect(context.repository.plays.last.position, 25);
    },
  );

  test('failed recovery surfaces its error without another retry', () async {
    final context = await create();
    await context.controller.poll();
    context.repository.onPlay = (_) async => throw StateError('expired again');
    context.repository.status = _status(state: 'stopped', position: 30);
    await context.controller.poll();
    expect(context.controller.error, contains('expired again'));
    expect(context.controller.started, isFalse);
    await context.controller.poll();
    expect(context.repository.plays, hasLength(2));
  });

  test(
    'volume media commands debounce and clamp before controlling TV',
    () async {
      final context = await create();
      await context.controller.poll();
      await command('volume', volume: 45);
      await command('volume', volume: 55);
      expect(context.repository.volumes, isEmpty);
      expect(context.controller.volume, 55);
      await Future<void>.delayed(const Duration(milliseconds: 280));
      expect(context.repository.volumes, [55]);
      context.controller.queueVolume(150, flush: true);
      await pumpEventQueue();
      expect(context.repository.volumes, [55, 100]);
    },
  );

  test('pending volume is not overwritten by a stale status', () async {
    final gate = Completer<void>();
    final repository = _CastRepository()..onVolume = (_) => gate.future;
    final context = await create(repository: repository);
    await context.controller.poll();
    context.controller.queueVolume(70, flush: true);
    await pumpEventQueue();
    repository.status = _status(volume: 40);
    await context.controller.poll();
    expect(context.controller.volume, 70);
    gate.complete();
    await pumpEventQueue();
    await context.controller.setMute(true);
    expect(repository.mutes, [true]);
  });

  test('all media transport commands reach the independent session', () async {
    final context = await create();
    await context.controller.poll();
    await command('pause');
    await command('play');
    await command('toggle');
    await command('seek', positionMs: 42000);
    expect(context.repository.castControls.map((call) => call.command), [
      'pause',
      'resume',
      'pause',
      'seek',
    ]);
    expect(context.repository.castControls.last.position, 42);
    await command('next');
    expect(context.controller.index, 1);
    await command('previous');
    expect(context.controller.index, 0);
  });

  test(
    'minimizing preserves casting and stop clears resources with final progress',
    () async {
      final context = await create();
      context.repository.status = _status(position: 44);
      await context.controller.poll();
      context.controller.setMinimized(true);
      expect(context.controller.active, isTrue);
      expect(context.controller.showMiniBar, isTrue);
      expect(context.repository.castControls, isEmpty);
      context.controller.queueVolume(65);
      final progress = await context.controller.stop();
      expect(progress, (index: 0, position: 44.0));
      expect(context.controller.active, isFalse);
      expect(context.controller.showMiniBar, isFalse);
      expect(context.controller.started, isFalse);
      expect(context.controller.position, 0);
      expect(context.controller.error, isNull);
      expect(context.repository.castControls.last.command, 'stop');
      expect(context.store.history.single.position, 44);
      expect(MediaControls.instance.owns(context.controller), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 280));
      expect(context.repository.volumes, isEmpty);
      final polls = context.repository.statusCalls;
      context.controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(context.repository.statusCalls, polls);
    },
  );

  test(
    'relay quality and route switches reuse current confirmed progress',
    () async {
      final context = await create();
      context.repository.status = _status(position: 54);
      await context.controller.poll();
      await context.controller.setRelayMode('direct');
      expect(context.repository.plays.last.relayMode, 'direct');
      expect(context.controller.activeMode, 'direct');
      expect(context.store.castRelayMode, 'direct');
      expect(getMedia()['keepAliveAudio'], isFalse);
      await context.controller.setQuality(720);
      expect(context.repository.plays.last.quality, 720);
      await context.controller.setRoute(2);
      expect(context.repository.plays.last.routeIndex, 2);
      expect(
        context.repository.plays
            .skip(1)
            .every((request) => request.position == 54),
        isTrue,
      );
      expect(context.repository.plays.last.durationMs, 100000);
      await context.controller.setRelayMode('invalid');
      await context.controller.setQuality(999);
      await context.controller.setRoute(5);
      expect(context.repository.plays, hasLength(4));
    },
  );

  test(
    'switchDevice stops the old renderer and remembers the new one',
    () async {
      final context = await create();
      await context.controller.poll();
      const bedroom = (
        id: 'http://192.168.1.30/device.xml',
        udn: 'uuid:bedroom',
        name: '卧室电视',
        hasVolume: false,
      );
      await context.controller.switchDevice(bedroom);
      expect(context.controller.device, bedroom);
      expect(context.repository.plays.last.device, bedroom);
      expect(context.repository.plays.last.position, 30);
      expect(context.repository.events, [
        'play:1:begin',
        'play:1:end',
        'stop',
        'play:1:begin',
        'play:1:end',
      ]);
      await pumpEventQueue();
      expect(context.store.savedCastDevices.first.id, bedroom.id);
    },
  );

  test('resume refreshes battery status and immediately polls once', () async {
    final context = await create();
    batteryIgnored = true;
    context.repository.status = _status(
      position: 61,
      mode: 'direct',
      vpnWarning: true,
    );
    final count = context.repository.statusCalls;
    context.controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(context.repository.statusCalls, count + 1);
    expect(context.controller.position, 61);
    expect(context.controller.batteryOptimizationIgnored, isTrue);
    expect(context.controller.activeMode, 'direct');
    expect(context.controller.vpnWarning, isTrue);
    expect(getMedia()['keepAliveAudio'], isFalse);
  });

  test(
    'notification denial is prompted at most once across controller sessions',
    () async {
      final context = await create();
      await context.controller.stop();
      await context.controller.start(
        repository: context.repository,
        store: context.store,
        detail: _detail(),
        device: _device,
      );
      await pumpEventQueue();
      expect(
        deviceCalls.where((call) => call == 'requestNotificationPermission'),
        hasLength(1),
      );
    },
  );

  test(
    'granted notifications and non-Android sessions do not prompt',
    () async {
      notificationGranted = true;
      final context = await create();
      expect(deviceCalls, isNot(contains('requestNotificationPermission')));
      await context.controller.stop();
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      deviceCalls.clear();
      await context.controller.start(
        repository: context.repository,
        store: context.store,
        detail: _detail(),
        device: _device,
      );
      await pumpEventQueue();
      expect(deviceCalls, isEmpty);
      expect(context.controller.batteryOptimizationIgnored, isTrue);
      expect(getMedia()['keepAliveAudio'], isFalse);
    },
  );

  test(
    'keepalive preference changes immediately update native media state',
    () async {
      final context = await create();
      expect(getMedia()['keepAliveAudio'], isTrue);
      await context.store.setCastKeepAliveAudio(false);
      await pumpEventQueue();
      expect(getMedia()['keepAliveAudio'], isFalse);
      await context.store.setCastKeepAliveAudio(true);
      await pumpEventQueue();
      expect(getMedia()['keepAliveAudio'], isTrue);
    },
  );

  test(
    'stale poll results cannot overwrite a newer episode or stopped session',
    () async {
      final context = await create();
      final gate = Completer<CastStatus>();
      final currentGate = Completer<CastStatus>();
      context.repository.onStatus = () => context.repository.statusCalls == 1
          ? gate.future
          : currentGate.future;
      final polling = context.controller.poll();
      await context.controller.playEpisode(1);
      final currentPolling = context.controller.poll();
      expect(context.repository.statusCalls, 2);
      gate.complete(_status(position: 95));
      await polling;
      expect(context.controller.index, 1);
      expect(context.controller.position, 0);
      expect(context.repository.next, isEmpty);
      await context.controller.poll();
      expect(context.repository.statusCalls, 2);
      currentGate.complete(_status(position: 24));
      await currentPolling;
      expect(context.controller.position, 24);
      context.repository.onStatus = null;
      await context.controller.stop();
      expect(context.controller.active, isFalse);
    },
  );

  test(
    'stop dispatches native stop immediately during an in-flight play and never republishes',
    () async {
      final store = await openStore();
      final repository = _CastRepository();
      final gate = Completer<CastPlayResult>();
      repository.onPlay = (_) => gate.future;
      final controller = CastSessionController(
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(controller.dispose);
      final starting = controller.start(
        repository: repository,
        store: store,
        detail: _detail(),
        device: _device,
      );
      await pumpEventQueue();
      expect(controller.busy, isTrue);
      final stopping = controller.stop();
      expect(controller.leaving, isTrue);
      expect(MediaControls.instance.owns(controller), isFalse);
      await pumpEventQueue();
      expect(repository.events, ['play:1:begin', 'stop']);
      gate.complete((name: _device.name, mode: 'relay', vpnWarning: false));
      await starting;
      await stopping;
      expect(controller.active, isFalse);
      expect(repository.events, ['play:1:begin', 'stop', 'play:1:end']);
      expect(mediaCalls.last.method, 'clear');
    },
  );

  test(
    'environment changes stop casting and incognito avoids watch history',
    () async {
      final context = await create(incognito: true);
      await context.controller.poll();
      context.controller.syncEnvironment(
        locked: false,
        television: false,
        profileEpoch: context.store.profileEpoch + 1,
      );
      await pumpEventQueue();
      expect(context.controller.active, isFalse);
      expect(context.store.history, isEmpty);
      expect(context.repository.castControls.last.command, 'stop');
    },
  );

  test(
    'a TV-side pause is not recovered as an unexpected disconnection',
    () async {
      final context = await create();
      await context.controller.poll();
      context.repository.status = _status(state: 'paused', position: 32);
      await context.controller.poll();
      context.repository.status = _status(state: 'stopped', position: 32);
      await context.controller.poll();
      expect(context.repository.plays, hasLength(1));
      expect(context.controller.index, 0);
      context.repository.status = _status(position: 34);
      await context.controller.poll();
      context.repository.status = _status(state: 'stopped', position: 34);
      await context.controller.poll();
      expect(context.repository.plays, hasLength(2));
    },
  );

  test('seamless advance discards old volume write bookkeeping', () async {
    final context = await create();
    context.repository.status = _status(position: 82);
    await context.controller.poll();
    await pumpEventQueue();
    final gate = Completer<void>();
    context.repository.onVolume = (_) => gate.future;
    context.controller.queueVolume(70, flush: true);
    await pumpEventQueue();
    context.repository.status = _status(advancedToNext: true, position: 1);
    await context.controller.poll();
    expect(context.controller.index, 1);
    gate.complete();
    await pumpEventQueue();
    context.repository.status = _status(position: 12, volume: 55);
    await context.controller.poll();
    expect(context.controller.volume, 55);
    expect(context.controller.volumeKnown, isTrue);
  });

  test(
    'enabling sleep after setNext cancels the native queue by repushing current position',
    () async {
      final context = await create();
      context.repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      expect(context.repository.next, hasLength(1));
      context.controller.setSleepAtEpisodeEnd(true);
      await pumpEventQueue();
      expect(context.repository.plays, hasLength(2));
      expect(context.repository.plays.last.position, 82);
      expect(context.controller.sleepAtEpisodeEnd, isTrue);
      context.repository.status = _status(position: 86);
      await context.controller.poll();
      expect(context.repository.next, hasLength(1));
    },
  );

  test(
    'new sessions recheck notification permissions after a stale check finishes',
    () async {
      final gate = Completer<bool>();
      var checks = 0;
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        deviceCalls.add(call.method);
        if (call.method == 'hasNotificationPermission') {
          return ++checks == 1 ? gate.future : false;
        }
        return false;
      });
      final context = await create();
      expect(checks, 1);
      await context.controller.stop();
      await context.controller.start(
        repository: context.repository,
        store: context.store,
        detail: _detail(),
        device: _device,
      );
      gate.complete(false);
      await pumpEventQueue();
      expect(checks, 2);
      expect(
        deviceCalls.where((call) => call == 'requestNotificationPermission'),
        hasLength(1),
      );
    },
  );

  test(
    'television mode and account locking stop independent sessions safely',
    () async {
      final context = await create();
      context.controller.syncEnvironment(
        locked: false,
        television: true,
        profileEpoch: context.store.profileEpoch,
      );
      await pumpEventQueue();
      expect(context.controller.active, isFalse);
      await context.controller.start(
        repository: context.repository,
        store: context.store,
        detail: _detail(),
        device: _device,
      );
      context.controller.syncEnvironment(
        locked: true,
        television: false,
        profileEpoch: context.store.profileEpoch,
      );
      await pumpEventQueue();
      expect(context.controller.active, isFalse);
      expect(
        context.repository.castControls.where((call) => call.command == 'stop'),
        hasLength(2),
      );
    },
  );

  test(
    'dispose releases media and prevents callbacks without awaiting teardown',
    () async {
      final store = await openStore();
      final repository = _CastRepository();
      final controller = CastSessionController(
        pollInterval: const Duration(hours: 1),
      );
      await controller.start(
        repository: repository,
        store: store,
        detail: _detail(),
        device: _device,
      );
      await controller.poll();
      var changes = 0;
      controller.addListener(() => changes++);
      controller.dispose();
      expect(MediaControls.instance.owns(controller), isFalse);
      final before = changes;
      await pumpEventQueue();
      expect(changes, before);
      expect(repository.castControls.last.command, 'stop');
      expect(controller.active, isFalse);
      await command('play');
      expect(repository.plays, hasLength(1));
    },
  );

  test('SavedCastDevice roundtrips identity and legacy records', () {
    final saved = SavedCastDevice(
      id: _device.id,
      udn: _device.udn,
      name: _device.name,
      hasVolume: true,
      manual: true,
      lastUsedAt: now,
    );
    final decoded = SavedCastDevice.fromJson(saved.toJson());
    expect(decoded.toCastDevice(), _device);
    expect(decoded.manual, isTrue);
    expect(decoded.lastUsedAt, now);
    final legacy = SavedCastDevice.fromJson({'id': 'tv', 'name': 'TV'});
    expect(legacy.udn, '');
    expect(legacy.manual, isFalse);
    expect(legacy.hasVolume, isFalse);
  });

  test(
    'saved devices deduplicate by UDN or ID and preserve manual identity',
    () async {
      final store = await openStore();
      await store.rememberCastDevice(_device, manual: true);
      const moved = (
        id: 'http://192.168.1.25/device.xml',
        udn: 'uuid:living-room',
        name: '重命名电视',
        hasVolume: false,
      );
      await store.rememberCastDevice(moved);
      expect(store.savedCastDevices, hasLength(1));
      expect(store.savedCastDevices.single.toCastDevice(), moved);
      expect(store.savedCastDevices.single.manual, isTrue);
      await store.rememberCastDevice((
        id: moved.id,
        udn: '',
        name: moved.name,
        hasVolume: true,
      ));
      expect(store.savedCastDevices, hasLength(1));
      expect(store.savedCastDevices.single.udn, moved.udn);
      expect(store.savedCastDevices.single.manual, isTrue);
      expect(store.savedCastDevices.single.hasVolume, isTrue);
      await store.removeSavedCastDevice(moved.id);
      expect(store.savedCastDevices, isEmpty);
    },
  );

  test(
    'concurrent remembers preserve the eight most recently used devices',
    () async {
      final store = await openStore();
      await Future.wait([
        for (var i = 0; i < 12; i++)
          store.rememberCastDevice((
            id: 'device-$i',
            udn: 'uuid:$i',
            name: 'TV $i',
            hasVolume: false,
          )),
      ]);
      expect(store.savedCastDevices.map((device) => device.id), [
        for (var i = 11; i >= 4; i--) 'device-$i',
      ]);
      final restarted = await restartStore(store);
      expect(
        restarted.savedCastDevices.map((device) => device.id),
        store.savedCastDevices.map((device) => device.id),
      );
      final timestamps = restarted.savedCastDevices
          .map((device) => device.lastUsedAt)
          .toList();
      expect(
        timestamps,
        orderedEquals([...timestamps]..sort((a, b) => b.compareTo(a))),
      );
    },
  );

  test(
    'cast settings stay device-local and persist without changing user settings',
    () async {
      final files = MemoryFiles();
      final store = await openStore({}, null, files);
      expect(store.castRelayMode, 'auto');
      expect(store.castKeepAliveAudio, isTrue);
      final userSettings = files.contents['users/default/settings.json'];
      await store.setCastRelayMode('direct');
      await store.setCastKeepAliveAudio(false);
      await store.rememberCastDevice(_device);
      await store.setCastRelayMode('invalid');
      expect(files.contents['users/default/settings.json'], userSettings);
      final settings = jsonDecode(files.contents['settings.json']!) as Map;
      expect(settings['castRelayMode'], 'direct');
      expect(settings['castKeepAliveAudio'], false);
      expect(settings['savedCastDevices'], hasLength(1));
      final restarted = await restartStore(store);
      expect(restarted.castRelayMode, 'direct');
      expect(restarted.castKeepAliveAudio, isFalse);
      expect(restarted.savedCastDevices.single.toCastDevice(), _device);
    },
  );

  test(
    'seamless advance is not dropped when seekEpoch changes during status poll',
    () async {
      final context = await create();
      context.repository.status = _status(position: 82, trackGeneration: 1);
      await context.controller.poll();
      await pumpEventQueue();
      final gate = Completer<CastStatus>();
      context.repository.onStatus = () => gate.future;
      final polling = context.controller.poll();
      await context.controller.setPlaying(false);
      gate.complete(
        _status(position: 1, advancedToNext: true, trackGeneration: 2),
      );
      await polling;
      expect(context.controller.index, 1);
      context.repository.onStatus = null;
      context.repository.status = _status(position: 5, trackGeneration: 2);
      await context.controller.poll();
      expect(context.controller.index, 1);
      expect(context.controller.position, 5);
    },
  );

  test(
    'direct single episode looping skips setNext and restarts at completion',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(loop: PlaybackLoop.episode),
      );
      final repository = _CastRepository()
        ..onPlay = (_) async =>
            (name: _device.name, mode: 'direct', vpnWarning: false);
      final context = await create(
        store: store,
        repository: repository,
        detail: _detail(count: 1),
      );
      repository.status = _status(mode: 'direct', position: 85);
      await context.controller.poll();
      await pumpEventQueue();
      expect(repository.next, isEmpty);
      repository.status = _status(
        state: 'stopped',
        mode: 'direct',
        position: 99,
      );
      await context.controller.poll();
      expect(repository.plays.map((play) => play.episode), [1, 1]);
      expect(repository.plays.last.position, 0);
    },
  );

  test(
    'auto direct playback falls back to relay once on async renderer failure while forced direct errors',
    () async {
      final repository = _CastRepository()
        ..onPlay = (request) async => (
          name: _device.name,
          mode: request.relayMode == 'relay' ? 'relay' : 'direct',
          vpnWarning: false,
        );
      final context = await create(repository: repository, relayMode: 'auto');
      expect(context.controller.activeMode, 'direct');
      repository.status = _status(
        state: 'stopped',
        mode: 'direct',
        position: 0,
      );
      await context.controller.poll();
      expect(repository.plays, hasLength(1));
      await context.controller.poll();
      expect(repository.plays, hasLength(2));
      expect(repository.plays.last.relayMode, 'relay');
      expect(context.controller.activeMode, 'relay');

      await context.controller.setRelayMode('direct');
      repository.status = _status(
        state: 'stopped',
        transportState: 'NO_MEDIA_PRESENT',
        mode: 'direct',
        position: 0,
        relTimeValid: false,
      );
      await context.controller.poll();
      await context.controller.poll();
      expect(repository.plays, hasLength(3));
      expect(context.controller.error, isNotNull);
    },
  );

  test(
    'retrying or playing after final episode completion replays from the start',
    () async {
      final context = await create(detail: _detail(count: 1));
      context.repository.status = _status(position: 98, duration: 100);
      await context.controller.poll();
      context.repository.status = _status(
        state: 'stopped',
        position: 100,
        duration: 100,
      );
      await context.controller.poll();
      expect(context.controller.completed, isTrue);
      expect(context.controller.started, isFalse);
      await context.controller.retry();
      expect(context.repository.plays.last.episode, 1);
      expect(context.repository.plays.last.position, 0);
    },
  );

  test(
    'TV-side resume clears user pause so subsequent completion still advances',
    () async {
      final context = await create();
      context.repository.status = _status(position: 40);
      await context.controller.poll();
      await context.controller.setPlaying(false);
      context.repository.status = _status(state: 'playing', position: 42);
      await context.controller.poll();
      context.repository.status = _status(state: 'stopped', position: 98);
      await context.controller.poll();
      expect(context.controller.index, 1);
    },
  );

  test(
    'reconfiguring quality, route, relay mode or sleep while paused defers replay until resume',
    () async {
      final context = await create();
      context.repository.status = _status(position: 82);
      await context.controller.poll();
      await pumpEventQueue();
      await context.controller.setPlaying(false);
      final count = context.repository.plays.length;
      await context.controller.setQuality(720);
      await context.controller.setRoute(1);
      await context.controller.setRelayMode('direct');
      context.controller.setSleepAtEpisodeEnd(true);
      await pumpEventQueue();
      expect(context.repository.plays, hasLength(count));
      expect(context.controller.state, 'paused');
      await context.controller.setPlaying(true);
      expect(context.repository.plays, hasLength(count + 1));
      expect(context.repository.plays.last.quality, 720);
      expect(context.repository.plays.last.routeIndex, 1);
      expect(context.repository.plays.last.relayMode, 'direct');
      expect(context.repository.plays.last.position, 82);
    },
  );

  test(
    'seamless advance waits for playing state before seeking past intro and fires onEnded on stop',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoSkip: true),
      );
      final show = _detail();
      final detail = DramaDetail(show.drama, [
        Episode({'id': 'one'}, 1),
        Episode({'id': 'two', 'introSeconds': 12}, 2),
      ]);
      final ended = <(int, double)>[];
      final repository = _CastRepository();
      final controller = CastSessionController(
        now: () => now,
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(controller.dispose);
      await controller.start(
        repository: repository,
        store: store,
        detail: detail,
        device: _device,
        onEnded: (index, position) => ended.add((index, position)),
      );
      repository.status = _status(position: 82, trackGeneration: 1);
      await controller.poll();
      await pumpEventQueue();
      repository.status = _status(
        state: 'loading',
        transportState: 'TRANSITIONING',
        position: 0,
        advancedToNext: true,
        trackGeneration: 2,
      );
      await controller.poll();
      expect(controller.index, 1);
      expect(
        repository.castControls.where((call) => call.command == 'seek'),
        isEmpty,
      );
      repository.status = _status(
        state: 'playing',
        position: 1,
        trackGeneration: 2,
      );
      await controller.poll();
      await pumpEventQueue();
      expect(repository.castControls.last.command, 'seek');
      expect(repository.castControls.last.position, 12);
      await controller.stop();
      expect(ended, [(1, 12.0)]);
    },
  );

  test('saved devices normalize UDN case and whitespace', () async {
    final store = await openStore();
    await store.rememberCastDevice((
      id: 'http://192.168.1.20/device.xml',
      udn: ' UUID:Living-Room ',
      name: '电视 A',
      hasVolume: true,
    ));
    await store.rememberCastDevice((
      id: 'http://192.168.1.29/device.xml',
      udn: 'uuid:living-room',
      name: '电视 B',
      hasVolume: true,
    ));
    expect(store.savedCastDevices, hasLength(1));
    expect(store.savedCastDevices.single.name, '电视 B');
  });
}
