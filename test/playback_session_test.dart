import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_preloader.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/playback_video_tuning.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _PlaybackRepository extends FakeRepository {
  _PlaybackRepository({this.planBuilder});

  final PlaybackPlan Function(int episode, int session, int route)? planBuilder;
  final resolved = <({int episode, int quality})>[];
  final released = <String>[];
  final preloaded = <int>[];
  final previews = <String>[];
  final cancelledPreviews = <String>[];
  var previewResponse = Completer<Map<String, dynamic>?>();

  @override
  Future<Map<String, dynamic>?> seekPreview(String session) {
    previews.add(session);
    return previewResponse.future;
  }

  @override
  Future<void> cancelSeekPreview(String session) async =>
      cancelledPreviews.add(session);

  var fallbacks = 0;
  final manualRoutes = <int>[];

  @override
  Future<PlaybackPlan> switchRoute(PlaybackPlan current, int index) async {
    manualRoutes.add(index);
    return _plan(route: index);
  }

  var resolveFailure = '';
  AppFailure? preloadFailure;
  var _sessions = 0;

  PlaybackPlan _plan({int episode = 0, int route = 0}) {
    _sessions++;
    if (planBuilder case final build?) {
      return build(episode, _sessions, route);
    }
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      decryptedUrl: 'https://media.test/$_sessions.m3u8?decrypt=1',
      session: 'session-$_sessions',
      routeIndex: route,
      routeCount: 2,
      quality: 1080,
      qualities: const [1080, 720],
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    resolved.add((episode: episode.number, quality: quality));
    if (resolveFailure.isNotEmpty) throw AppFailure(resolveFailure);
    return _plan(episode: episode.number);
  }

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    fallbacks++;
    return _plan(route: current.routeIndex + 1);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    preloaded.add(episode.number);
    if (preloadFailure case final failure?) throw failure;
    return _plan(episode: episode.number);
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

final _show = drama('show', title: '测试剧');

class _SeekPlayer extends FakePlayer {
  Future<void> Function(Duration)? beforeSeek;
  final playedAt = <Duration>[];

  @override
  Future<void> seek(Duration duration) async {
    await beforeSeek?.call(duration);
    await super.seek(duration);
  }

  @override
  Future<void> play() async {
    playedAt.add(state.position);
    await super.play();
  }
}

class _LaggingSeekPlayer extends FakePlayer {
  bool failSeek = false;

  @override
  Future<void> seek(Duration duration) async {
    if (failSeek) throw StateError('seek failed');
    seeks.add(duration);
  }
}

class _PropertyPlatform implements NativePlayer {
  final properties = <String, String>{};
  final commands = <List<String>>[];

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    commands.add(command);
  }

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    properties[property] = value;
  }

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async => properties[property] ?? '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowDisposalPlayer extends FakePlayer {
  final readyToDispose = Completer<void>();

  @override
  Future<void> dispose() async {
    await readyToDispose.future;
    await super.dispose();
  }
}

class _BufferPlayer extends FakePlayer {
  final _buffer = StreamController<Duration>.broadcast(sync: true);
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _duration = StreamController<Duration>.broadcast(sync: true);
  final _error = StreamController<String>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);

  late final PlayerStream _stream = PlayerStream(
    const Stream.empty(),
    _playing.stream,
    _completed.stream,
    _position.stream,
    _duration.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _buffering.stream,
    const Stream.empty(),
    _buffer.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _error.stream,
  );

  @override
  PlayerStream get stream => _stream;

  void emitBuffer(Duration buffer) {
    state = state.copyWith(buffer: buffer);
    _buffer.add(buffer);
  }

  @override
  void progress(Duration position, {Duration? duration}) {
    state = state.copyWith(
      position: position,
      duration: duration ?? state.duration,
    );
    if (duration != null) _duration.add(duration);
    _position.add(position);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await super.open(playable, play: play);
    _playing.add(play);
  }
}

Future<(PlaybackSession, FakePlayer)> _open(
  _PlaybackRepository repository,
  LocalStore store, {
  int index = 0,
  double position = 0,
  FakePlayer? standby,
  FakePlayer? activePlayer,
  bool autoplay = true,
}) async {
  final player = activePlayer ?? FakePlayer();
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: dramaDetail(_show, count: 3),
    player: player,
    standby: standby,
    index: index,
    position: position,
    autoplay: autoplay,
  );
  addTearDown(() {
    if (_closed.add(session)) session.dispose();
  });
  await pumpEventQueue();
  return (session, player);
}

final _closed = <PlaybackSession>{};

void _close(PlaybackSession session) {
  _closed.add(session);
  session.dispose();
}

Duration _seconds(num value) => Duration(milliseconds: (value * 1000).round());

Future<void> _settle(FakePlayer player) async {
  player.state = player.state.copyWith(buffer: _seconds(80));
  player.progress(_seconds(60), duration: _seconds(100));
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await pumpEventQueue();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'completed seek revision waits for the settled target, including small seeks',
    () async {
      final store = await openStore();
      final player = _LaggingSeekPlayer();
      final (session, _) = await _open(
        _PlaybackRepository(),
        store,
        activePlayer: player,
      );
      player.progress(_seconds(10), duration: _seconds(90));
      final initial = session.completedSeekRevision;
      expect(await session.seekTo(_seconds(10.05)), isTrue);
      expect(session.completedSeekRevision, initial);
      player.progress(_seconds(10));
      player.buffer(true);
      expect(session.completedSeekRevision, initial);
      player.progress(_seconds(10.05));
      expect(session.completedSeekRevision, initial + 1);
      player.progress(_seconds(10.1));
      expect(session.completedSeekRevision, initial + 1);
      expect(await session.seekTo(_seconds(40)), isTrue);
      player.progress(_seconds(10.15));
      expect(session.completedSeekRevision, initial + 1);
      player.progress(_seconds(40));
      expect(session.completedSeekRevision, initial + 2);
    },
  );

  test('failed and superseded seeks cannot complete an old revision', () async {
    final store = await openStore();
    final player = _LaggingSeekPlayer();
    final (session, _) = await _open(
      _PlaybackRepository(),
      store,
      activePlayer: player,
    );
    player.progress(_seconds(10), duration: _seconds(90));
    player.failSeek = true;
    expect(await session.seekTo(_seconds(20)), isFalse);
    player.progress(_seconds(20));
    expect(session.completedSeekRevision, 0);
    player.failSeek = false;
    await session.seekTo(_seconds(30));
    await session.seekTo(_seconds(40));
    player.progress(_seconds(30));
    expect(session.completedSeekRevision, 0);
    await session.next();
    player.progress(_seconds(40), duration: _seconds(90));
    expect(session.completedSeekRevision, 0);
  });

  test('两集手动拖过相似片头才建议，接受后下一集生效且可撤销', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    await session.setAutoSkip(true);
    player.progress(_seconds(1), duration: _seconds(100));
    await session.seekTo(_seconds(12), manual: true);
    player.progress(_seconds(2));
    await session.seekTo(_seconds(13), manual: true);
    expect(session.skipSuggestion.isEmpty, isTrue);
    await session.next();
    player.progress(_seconds(1), duration: _seconds(100));
    await session.seekTo(_seconds(12));
    expect(session.skipSuggestion.isEmpty, isTrue);
    player.progress(_seconds(1));
    await session.seekTo(_seconds(12), manual: true);
    expect(session.skipSuggestion.introSeconds, 12);
    expect(session.notice.value?.suggestion, isTrue);
    expect(store.playbackPreferences.skipRules, isEmpty);
    await session.acceptSkipSuggestion();
    expect(session.seriesSkipRule?.introSeconds, 12);
    expect(session.skipSuggestion.isEmpty, isTrue);
    player.seeks.clear();
    await session.next();
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    session.undoSkipIntro();
    await pumpEventQueue();
    expect(player.seeks.last, Duration.zero);
  });

  test('连续在片尾切集只生成建议，片尾按各集时长计算', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    await session.setAutoSkip(true);
    player.progress(_seconds(90), duration: _seconds(100));
    await session.next();
    player.progress(_seconds(108), duration: _seconds(120));
    await session.next();
    expect(session.skipSuggestion.outroSeconds, 10);
    expect(session.skipRule.isEmpty, isTrue);
    await session.acceptSkipSuggestion();
    await session.play(0);
    player.progress(_seconds(69), duration: _seconds(80));
    expect(session.index, 0);
    player.progress(_seconds(70));
    await pumpEventQueue();
    expect(session.index, 1);
  });

  test('单集例外优先于整剧和站源标记，极短剧集不套用整剧规则', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    session.episode.raw['introSeconds'] = 8;
    expect(session.skipRule.introSeconds, 8);
    await session.setSkipRule(series: true, introSeconds: 14, outroSeconds: 12);
    expect(session.skipRule.introSeconds, 14);
    await session.setSkipRule(introSeconds: 0, outroSeconds: 0);
    expect(session.hasEpisodeSkipRule, isTrue);
    expect(session.skipRule.isEmpty, isTrue);
    await session.setAutoSkip(true);
    player.progress(_seconds(1), duration: _seconds(40));
    await session.setSkipRule(clear: true);
    player.progress(_seconds(32));
    expect(player.seeks, isEmpty);
    expect(session.index, 0);
    await session.setSkipRule(series: true, clear: true);
    expect(session.skipRule.introSeconds, 8);
    await session.play(0);
    await pumpEventQueue();
    expect(player.seeks, [_seconds(8)]);
  });

  test('无痕不学习和持久化整剧规则，退出后丢弃临时规则', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    await session.setAutoSkip(true);
    await store.setIncognitoBrowse('all');
    for (var index = 0; index < 2; index++) {
      await session.play(index);
      player.progress(_seconds(1), duration: _seconds(90));
      await session.seekTo(_seconds(12), manual: true);
    }
    expect(session.skipSuggestion.isEmpty, isTrue);
    await session.setSkipRule(series: true, introSeconds: 10);
    expect(session.skipRule.introSeconds, 10);
    expect(store.playbackPreferences.skipRules, isEmpty);
    await store.setIncognitoBrowse('off');
    expect(session.skipRule.isEmpty, isTrue);
  });

  test('无痕时发起的拖动即使在退出无痕后完成也不参与学习', () async {
    final store = await openStore();
    final player = _SeekPlayer();
    final (session, _) = await _open(
      _PlaybackRepository(),
      store,
      activePlayer: player,
    );
    await session.setAutoSkip(true);
    await store.setIncognitoBrowse('all');
    player.progress(_seconds(1), duration: _seconds(100));
    final pending = Completer<void>();
    player.beforeSeek = (_) => pending.future;
    final seek = session.seekTo(_seconds(12), manual: true);
    await store.setIncognitoBrowse('off');
    pending.complete();
    await seek;
    await session.next();
    player.progress(_seconds(1), duration: _seconds(100));
    await session.seekTo(_seconds(12), manual: true);
    expect(session.skipSuggestion.isEmpty, isTrue);
  });

  test('播放器识别出纯音频后不再使用已缓存的站源片头', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    session.episode.raw['introSeconds'] = 8;
    expect(session.skipRule.introSeconds, 8);
    player.setTracks(hasAudio: true);
    expect(session.skipRule.isEmpty, isTrue);
    player.setTracks(hasAudio: true, hasVideo: true);
    expect(session.skipRule.introSeconds, 8);
  });

  test('取消后再次拖动可立即取图，旧请求完成时不影响新请求', () async {
    final store = await openStore();
    final repository = _PlaybackRepository(
      planBuilder: (_, id, _) => PlaybackPlan(
        url: 'https://media.test/$id.mp4',
        session: 'session-$id',
        hasPreview: true,
      ),
    );
    final (session, player) = await _open(repository, store);
    player.progress(_seconds(1), duration: _seconds(100));
    player.state = player.state.copyWith(buffer: _seconds(30));
    final first = session.loadSeekPreview();
    session.cancelSeekPreview();
    final previous = repository.previewResponse;
    repository.previewResponse = Completer<Map<String, dynamic>?>();
    final second = session.loadSeekPreview();
    expect(repository.previews, ['session-1', 'session-1']);
    previous.complete(null);
    expect(await first, isNull);
    expect(await session.loadSeekPreview(), isNull);
    expect(repository.previews, hasLength(2));
    await store.setIncognitoBrowse('all');
    expect(repository.cancelledPreviews, ['session-1', 'session-1']);
    expect(session.canPreview, isFalse);
    repository.previewResponse.complete(null);
    expect(await second, isNull);
  });

  test('整剧规则跳过片尾时，无缝切集也会保存上一集的已看完状态', () async {
    final store = await openStore();
    final queue = FakeSeamlessPlatform();
    final (session, player) = await _open(
      _PlaybackRepository(),
      store,
      activePlayer: FakePlayer()..platform = queue,
    );
    await session.setAutoSkip(true);
    await session.setSkipRule(series: true, outroSeconds: 10);
    await _settle(player);
    expect(queue.queued, hasLength(1));
    player.progress(_seconds(90));
    await pumpEventQueue();
    expect(queue.advanceCalls, 1);
    expect(session.index, 1);
    expect(store.watched(_show.id)?.episode, 1);
    expect(store.watched(_show.id)?.finished, isTrue);
  });

  test('锁定播放器或禁用站源会取消取图，并通知界面撤下预览', () async {
    final store = await openStore();
    final repository = _PlaybackRepository(
      planBuilder: (_, id, _) => PlaybackPlan(
        url: 'https://media.test/$id.mp4',
        session: 'session-$id',
        hasPreview: true,
      ),
    );
    final (session, player) = await _open(repository, store);
    player.progress(_seconds(1), duration: _seconds(100));
    player.state = player.state.copyWith(buffer: _seconds(30));
    final first = session.loadSeekPreview();
    session.setLocked(true);
    expect(session.canPreview, isFalse);
    expect(repository.cancelledPreviews, ['session-1']);
    repository.previewResponse.complete(null);
    expect(await first, isNull);

    session.setLocked(false);
    repository.previewResponse = Completer<Map<String, dynamic>?>();
    final second = session.loadSeekPreview();
    var notified = false;
    session.addListener(() => notified = true);
    await store.setSourceEnabled(_show.source, false);
    expect(notified, isTrue);
    expect(session.canPreview, isFalse);
    expect(repository.cancelledPreviews, ['session-1', 'session-1']);
    repository.previewResponse.complete(null);
    expect(await second, isNull);
  });

  test('旧的单集设置中片尾与片头重叠时，仍跳过有效片头且不会提前切集', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    await session.setSkipRule(introSeconds: 12, outroSeconds: 10);
    await session.setAutoSkip(true);
    player.progress(_seconds(1), duration: _seconds(20));
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    player.progress(_seconds(15));
    expect(session.index, 0);
  });

  test('起播和进度事件不请求预览，缓冲不足不取图，切集取消并丢弃旧结果', () async {
    final store = await openStore();
    final repository = _PlaybackRepository(
      planBuilder: (episode, id, route) => PlaybackPlan(
        url: 'https://media.test/$id.mp4',
        session: 'session-$id',
        hasPreview: true,
      ),
    );
    final (session, player) = await _open(repository, store);
    player.progress(_seconds(1), duration: _seconds(100));
    expect(await session.loadSeekPreview(), isNull);
    expect(repository.previews, isEmpty);
    player.state = player.state.copyWith(buffer: _seconds(30));
    for (var position = 2; position < 10; position++) {
      player.progress(_seconds(position));
    }
    expect(repository.previews, isEmpty);
    expect(session.canPreview, isTrue);
    final pending = session.loadSeekPreview();
    expect(await session.loadSeekPreview(), isNull);
    expect(repository.previews, ['session-1']);
    await session.next();
    expect(repository.cancelledPreviews, ['session-1']);
    repository.previewResponse.complete({'image': 'invalid'});
    expect(await pending, isNull);
    expect(session.previewCached, isFalse);
    expect(repository.previews, hasLength(1));
    expect(player.seeks, isEmpty);
  });

  test('拖动只解码同一张图，倍速下缓冲不足不请求，切集后释放缓存', () async {
    final store = await openStore();
    final repository = _PlaybackRepository(
      planBuilder: (episode, id, route) => PlaybackPlan(
        url: 'https://media.test/$id.mp4',
        session: 'session-$id',
        hasPreview: true,
      ),
    );
    final (session, player) = await _open(repository, store);
    await session.setSpeed(2);
    player.progress(_seconds(4), duration: _seconds(100));
    player.state = player.state.copyWith(buffer: _seconds(16));
    expect(session.canPreview, isFalse);
    player.state = player.state.copyWith(buffer: _seconds(24));
    expect(session.canPreview, isTrue);
    repository.previewResponse.complete({
      'columns': 2,
      'rows': 1,
      'intervalMs': 0,
      'image':
          '/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAA'
          'A6ABAAMAAAABAAEAAKACAAQAAAABAAAAEKADAAQAAAABAAAAEAAAAAD/7QA4UGhvdG9zaG9wIDMu'
          'MAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/8AAEQgAEAAQAwEiAAIR'
          'AQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAAB'
          'fQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5'
          'OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeo'
          'qaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMB'
          'AQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYS'
          'QVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNU'
          'VVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5'
          'usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMF'
          'BgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8PD//bAEMBAgIC'
          'BAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ'
          'EBAQEP/dAAQAAf/aAAwDAQACEQMRAD8A8/qxVerFfuHhn/zEf9u/+3H1X7Qf/mS/9zH/ALgP/9k=',
    });
    final first = await session.loadSeekPreview();
    expect(first?.image.width, 16);
    expect(first?.grid.frameAt(50000, 100000), 1);
    first?.image.dispose();
    final second = await session.loadSeekPreview();
    expect(second?.image.height, 16);
    expect(repository.previews, hasLength(1));
    expect(session.previewCached, isTrue);
    await session.next();
    expect(session.previewCached, isFalse);
    second?.image.dispose();
  });

  test('intro skips once and undo can replay the opening', () async {
    final store = await openStore();
    await store.setPlaybackPreferences(
      const PlaybackPreferences(autoSkip: true),
    );
    final (session, player) = await _open(_PlaybackRepository(), store);
    await session.setSkipRule(introSeconds: 16);
    player.progress(_seconds(2), duration: _seconds(120));
    await pumpEventQueue();
    expect(player.seeks, [_seconds(16)]);
    expect(session.notice.value?.undo, _seconds(2));
    session.undoSkipIntro();
    await pumpEventQueue();
    player.progress(_seconds(3));
    expect(player.seeks, [_seconds(16), _seconds(2)]);
  });

  test(
    'outro advances and marks the episode watched without copying its rule',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoSkip: true),
      );
      final (session, player) = await _open(repository, store);
      await session.setSkipRule(outroSeconds: 14);
      player.progress(_seconds(87), duration: _seconds(100));
      await pumpEventQueue();
      expect(repository.resolved.map((entry) => entry.episode), [1, 2]);
      expect(session.index, 1);
      expect(session.skipRule.isEmpty, isTrue);
      expect(store.watched(_show.id)?.finished, isTrue);
    },
  );

  test(
    'end-of-episode sleep takes priority over outro skip and repeat',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoSkip: true),
      );
      final (session, player) = await _open(_PlaybackRepository(), store);
      await session.setSkipRule(outroSeconds: 14);
      session.setSleepTimer(episodeEnd: true);
      player.progress(_seconds(87), duration: _seconds(100));
      expect(session.index, 0);
      await session.setLoopMode(PlaybackLoop.episode);
      player.finish();
      await pumpEventQueue();
      expect(player.seeks, isEmpty);
      expect(session.paused, isTrue);
    },
  );

  test(
    'single episode loop restarts the same stream after normal completion',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);
      await session.setLoopMode(PlaybackLoop.episode);
      player.progress(_seconds(50), duration: _seconds(100));
      player.finish();
      await pumpEventQueue();
      expect(player.seeks, [Duration.zero]);
      expect(player.state.playing, isTrue);
      expect(repository.resolved, hasLength(1));
    },
  );

  test(
    'A–B repeat seeks to A and clears its points on the next episode',
    () async {
      final store = await openStore();
      final (session, player) = await _open(_PlaybackRepository(), store);
      player.progress(_seconds(6), duration: _seconds(100));
      session.markLoopA();
      expect(await session.markLoopB(), isFalse);
      player.progress(_seconds(10));
      expect(await session.markLoopB(), isTrue);
      player.progress(_seconds(11));
      await pumpEventQueue();
      expect(player.seeks, [_seconds(6)]);
      await session.next();
      expect(session.loopA, isNull);
      expect(session.loopB, isNull);
    },
  );

  test('HD sources bypass Anime4K even when a preset is enabled', () async {
    final store = await openStore();
    final native = _PropertyPlatform();
    final fake = FakePlayer()..platform = native;
    final (session, player) = await _open(
      _PlaybackRepository(),
      store,
      activePlayer: fake,
    );
    player.resize(1920, 1080);
    await session.setVideoEnhancement(VideoEnhancement.standard);
    player.resize(3840, 2160);
    player.resize(1080, 1920);
    player.resize(1280, 720);
    await pumpEventQueue();
    expect(native.commands, isEmpty);
    expect(allowsVideoEnhancement(1279), isTrue);
    expect(allowsVideoEnhancement(1280), isFalse);
    expect(allowsVideoEnhancement(0), isFalse);
  });

  test('frame drop guard requires three consecutive bad samples', () {
    final guard = FrameDropGuard();
    for (final count in [0, 8, 16, 17, 24, 32]) {
      expect(guard.sample(count), isFalse);
    }
    expect(guard.sample(41), isTrue);
    expect(guard.sample(null), isFalse);
    expect(guard.sample(50), isFalse);
  });

  test(
    'manual route selection can return to the first route without losing position',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);
      player.progress(_seconds(24.5), duration: _seconds(100));
      expect(session.routeCount, 2);
      expect(await session.switchRoute(1), isTrue);
      expect(session.routeIndex, 1);
      expect(player.opened.last.start, _seconds(24.5));
      player.progress(_seconds(28), duration: _seconds(100));
      expect(await session.switchRoute(0), isTrue);
      expect(session.routeIndex, 0);
      expect(player.opened.last.start, _seconds(28));
      expect(await session.switchRoute(2), isFalse);
      expect(repository.manualRoutes, [1, 0]);
    },
  );

  test(
    'cross-source playback aligns by episode number and carries settings and position',
    () async {
      final previous = SourceSite.allValues;
      addTearDown(() => SourceSite.install(previous));
      SourceSite.install([
        const SourceSite('hongguo', '红果', ''),
        const SourceSite('other', '其他源', ''),
        const SourceSite('nearest', '相邻源', ''),
      ]);
      final target = drama('show', source: 'other', title: _show.title);
      final nearest = drama('show', source: 'nearest', title: _show.title);
      final repository = _PlaybackRepository()
        ..details[target.id] = DramaDetail(target, [
          Episode({'id': 'e4'}, 4),
          Episode({'id': 'e2'}, 2),
        ])
        ..details[nearest.id] = DramaDetail(nearest, [
          Episode({'id': 'e3'}, 3),
          Episode({'id': 'e1'}, 1),
        ]);
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 1);
      await session.setSpeed(1.5);
      await session.toggleDanmaku();
      final danmaku = session.danmakuEnabled;
      player.progress(_seconds(31.25), duration: _seconds(100));
      expect(await session.switchSourceDrama(target), (
        requestedEpisode: 2,
        playedEpisode: 2,
      ));
      expect(session.detail.drama.id, target.id);
      expect(session.index, 1);
      expect(player.opened.last.start, _seconds(31.25));
      expect(session.speed, 1.5);
      expect(player.rates.last, 1.5);
      expect(session.danmakuEnabled, danmaku);
      expect(store.watched(_show.id)?.episode, 2);
      expect(await session.switchSourceDrama(nearest), (
        requestedEpisode: 2,
        playedEpisode: 1,
      ));
      expect(session.episode.number, 1);
      expect(player.opened.last.start, _seconds(31.25));
    },
  );

  test(
    'ineligible or failed target does not stop the current playback',
    () async {
      final previous = SourceSite.allValues;
      addTearDown(() => SourceSite.install(previous));
      SourceSite.install([
        const SourceSite('hongguo', '红果', ''),
        const SourceSite('other', '其他源', ''),
        const SourceSite('adult', '限制源', '', adult: true),
      ]);
      final store = await openStore();
      final target = drama('show', source: 'other', title: _show.title);
      final repository = _PlaybackRepository()
        ..details[target.id] = dramaDetail(target, count: 3);
      final (session, player) = await _open(repository, store);
      final stops = player.stops;
      expect(
        await session.switchSourceDrama(drama('show', source: 'adult')),
        isNull,
      );
      repository.resolveFailure = '目标不可用';
      await expectLater(
        session.switchSourceDrama(target),
        throwsA(isA<AppFailure>()),
      );
      expect(session.detail.drama.id, _show.id);
      expect(player.opened, hasLength(1));
      expect(player.stops, stops);
      expect(session.switchingPlayback, isFalse);
    },
  );

  test('blocked words saved elsewhere reach the playing session', () async {
    final store = await openStore();
    final (session, _) = await _open(_PlaybackRepository(), store);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(danmakuWords: const ['剧透']),
    );
    expect(session.danmaku.blockedWords, ['剧透']);
  });

  test('opens the episode at the resume position and saves progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 30,
    );

    expect(session.ready, isTrue);
    expect(session.episode.number, 2);
    expect(repository.resolved.single, (episode: 2, quality: 0));
    expect(player.opened.single.uri, 'https://media.test/1.m3u8');
    expect(player.opened.single.start, _seconds(30));
    expect(player.rates, [1.0]);
    expect(session.qualityLabel, '自动（1080P）');

    player.progress(_seconds(40), duration: _seconds(100));
    await session.saveProgress();
    final watch = store.watched(_show.id)!;
    expect(watch.episode, 2);
    expect(watch.position, 40);
    expect(watch.duration, 100);
  });

  test('a finished episode moves on to the next one', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, isNull);
    expect(repository.released, contains('session-1'));
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('the last episode stops at its end instead of looping', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store, index: 2);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 2);
    expect(player.opened, hasLength(1));
    expect(store.watched(_show.id)!.episode, 3);
  });

  test('a player error switches to the other route at the same spot', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(20), duration: _seconds(100));
    player.fail('connection reset by https://media.test/1.m3u8?token=x');
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    await pumpEventQueue();

    expect(repository.fallbacks, 1);
    expect(repository.resolved, hasLength(1));
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, _seconds(20));
    expect(session.ready, isTrue);
    expect(repository.released, contains('session-1'));
  });

  for (final error in [
    'ERROR_CODE_IO_BAD_HTTP_STATUS: 403',
    'ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT',
  ]) {
    test(
      'network ExoPlayer errors try another route before mpv: $error',
      () async {
        final repository = _PlaybackRepository();
        final store = await openStore();
        final player = FakePlayer()..platform = FakeSeamlessPlatform();
        final fallback = FakePlayer();
        final session = PlaybackSession(
          repository: repository,
          store: store,
          detail: dramaDetail(_show, count: 3),
          player: player,
          nativeFallback: () => fallback,
          index: 0,
        );
        addTearDown(() async {
          session.dispose();
          await pumpEventQueue();
        });
        await pumpEventQueue();

        player.fail(error);
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        await pumpEventQueue();

        expect(session.player, same(player));
        expect(repository.fallbacks, 1);
        expect(repository.resolved, hasLength(1));
        expect(player.opened, hasLength(2));
        expect(fallback.opened, isEmpty);
      },
    );
  }

  test(
    'network errors exhaust route refresh before falling back to mpv',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: 'https://media.test/$session.m3u8',
          session: 'session-$session',
          routeCount: 1,
        ),
      );
      final store = await openStore();
      final player = FakePlayer()..platform = FakeSeamlessPlatform();
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      player.fail('ERROR_CODE_IO_NETWORK_CONNECTION_FAILED');
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      await pumpEventQueue();
      expect(repository.resolved, hasLength(2));

      player.fail('ERROR_CODE_IO_NETWORK_CONNECTION_FAILED');
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(fallback.opened, hasLength(1));
    },
  );

  test('a quality change is saved and reloads where it was', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(15), duration: _seconds(100));
    await session.setQuality(720);

    expect(store.playbackPreferences.quality, 720);
    expect(repository.resolved.last, (episode: 1, quality: 720));
    expect(player.opened.last.start, _seconds(15));
    expect(session.qualityLabel, '720P');
  });

  test('ending a boost restores the saved playback speed', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    await session.setSpeed(1.5);
    expect(store.playbackPreferences.speed, 1.5);
    expect(player.rates.last, 1.5);

    session.beginBoost();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.boosting, isTrue);
    expect(player.rates.last, 2);
    expect(session.endBoost(), isTrue);
    await pumpEventQueue();
    expect(player.rates.last, 1.5);
    expect(session.endBoost(), isFalse);
  });

  for (final (locked, target) in [
    (false, 1.5),
    (false, 1.25),
    (true, 1.5),
    (true, 1.25),
  ]) {
    final boost = locked ? 'locked' : 'held';
    final change = target == 1.5 ? 'reselecting' : 'changing';
    test('$change the regular speed clears a $boost boost', () async {
      final store = await openStore();
      final (session, player) = await _open(_PlaybackRepository(), store);
      await session.setSpeed(1.5);
      if (locked) {
        session.setBoostLocked(true);
      } else {
        session.holdBoost();
      }
      await pumpEventQueue();
      expect(session.boosting, isTrue);
      expect(session.boostLocked, locked);
      expect(player.rates.last, 2);

      await session.setSpeed(target);

      expect(session.boosting, isFalse);
      expect(session.boostLocked, isFalse);
      expect(session.speed, target);
      expect(store.playbackPreferences.speed, target);
      expect(player.rates.last, target);
    });
  }

  test('a volume change while paused flushes audio before resuming', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(12), duration: _seconds(100));
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.state.playing, isFalse);

    expect(session.toggleMute(), 0);
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    expect(player.state.playing, isTrue);

    session.togglePlayback();
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, hasLength(1));
  });

  test('a failed resolve shows the reason and retry loads again', () async {
    final repository = _PlaybackRepository()..resolveFailure = '站源暂时不可用';
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    expect(session.ready, isFalse);
    expect(session.error, '站源暂时不可用');
    expect(player.opened, isEmpty);

    repository.resolveFailure = '';
    await session.retry();
    expect(session.error, isNull);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(1));
  });

  test('restarting after a failure opens the same episode from zero', () async {
    final repository = _PlaybackRepository()..resolveFailure = '播放地址暂不可用';
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 35,
    );
    expect(session.currentPosition, 35);
    expect(session.error, isNotNull);

    repository.resolveFailure = '';
    await session.retryFromStart();
    expect(repository.resolved.last.episode, 2);
    expect(player.opened.single.start, isNull);
    expect(session.currentPosition, 0);
  });

  test('switching users pauses and stops recording progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore(viewerPreferences);
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(30), duration: _seconds(100));
    await store.switchProfile('viewer');
    await pumpEventQueue();

    expect(player.state.playing, isFalse);
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);
    expect(() => session.setSpeed(2), throwsStateError);
  });

  test('closing saves progress and releases the session and player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(50), duration: _seconds(100));
    _close(session);
    await pumpEventQueue();

    expect(store.watched(_show.id)!.position, 50);
    expect(repository.released, contains('session-1'));
    expect(player.disposed, isTrue);
  });

  test(
    'macOS and Linux exit waits for a closing session and disposes an open session',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = _SlowDisposalPlayer();
      final (closingSession, _) = await _open(
        repository,
        store,
        standby: standby,
      );
      final (_, openPlayer) = await _open(repository, store);

      _close(closingSession);
      var readyToExit = false;
      final exit = PlaybackSession.disposeForAppExit().then((_) {
        readyToExit = true;
      });
      try {
        await pumpEventQueue();
        expect(openPlayer.disposed, isTrue);
        expect(readyToExit, isFalse);
      } finally {
        standby.readyToDispose.complete();
        await exit;
      }
      expect(standby.disposed, isTrue);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test('video size sets the aspect ratio', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.resize(1920, 1080);
    expect(session.aspectRatio, closeTo(16 / 9, .001));
    expect(
      videoDisplaySize(const VideoParams(w: 1920, h: 1080, rotate: 90)),
      const Size(1080, 1920),
    );
  });

  test('a paused preopen records nothing until it starts', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      position: 30,
      autoplay: false,
    );

    expect(player.opened.single.start, _seconds(30));
    expect(player.state.playing, isFalse);
    player.progress(_seconds(31), duration: _seconds(100));
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);

    session.start(0, position: 31);
    await pumpEventQueue();
    expect(player.state.playing, isTrue);
    expect(player.opened, hasLength(1));
    expect(player.seeks, isEmpty);
    await session.saveProgress();
    expect(store.watched(_show.id)!.position, 31);
  });

  test(
    'starting a different episode than the preopened one loads it',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        position: 30,
        autoplay: false,
      );

      session.start(2);
      await pumpEventQueue();

      expect(session.index, 2);
      expect(repository.resolved.last.episode, 3);
      expect(player.opened.last.start, isNull);
      expect(player.state.playing, isTrue);
    },
  );

  test(
    'starting a preopened episode at a new position seeks and reuses it',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        position: 45,
        autoplay: false,
      );

      session.start(0, position: 0);
      await pumpEventQueue();

      expect(repository.resolved, hasLength(1));
      expect(player.opened, hasLength(1));
      expect(player.seeks, [Duration.zero]);
      expect(player.state.position, Duration.zero);
      expect(player.state.playing, isTrue);
    },
  );

  test('starting a paused episode at zero uses its actual position', () async {
    final (session, player) = await _open(
      _PlaybackRepository(),
      await openStore(),
    );
    player.progress(_seconds(38), duration: _seconds(100));
    session.setPlaying(false);
    expect(player.state.playing, isFalse);

    session.start(0);
    await pumpEventQueue();

    expect(player.seeks, [Duration.zero]);
    expect(player.opened, hasLength(1));
    expect(player.state.position, Duration.zero);
    expect(player.state.playing, isTrue);
  });

  test('a failed start seek reopens at the requested position', () async {
    final player = _SeekPlayer()
      ..beforeSeek = (_) async => throw StateError('seek failed');
    final (session, _) = await _open(
      _PlaybackRepository(),
      await openStore(),
      position: 30,
      autoplay: false,
      activePlayer: player,
    );
    session.start(0, position: 6);
    await pumpEventQueue();

    expect(player.playedAt, isEmpty);
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, _seconds(6));
    expect(player.state.playing, isTrue);
  });

  test('starting in the background does not play an opened episode', () async {
    final player = _SeekPlayer();
    final (session, _) = await _open(
      _PlaybackRepository(),
      await openStore(),
      autoplay: false,
      activePlayer: player,
    );
    session.setForeground(false);
    session.start(0);
    await pumpEventQueue();

    expect(player.playedAt, isEmpty);
    expect(player.state.playing, isFalse);
  });

  test('only the latest start plays during overlapping seeks', () async {
    final firstSeek = Completer<void>();
    final entered = Completer<void>();
    final player = _SeekPlayer()
      ..beforeSeek = (target) {
        if (target == _seconds(5)) {
          entered.complete();
          return firstSeek.future;
        }
        return Future.value();
      };
    final (session, _) = await _open(
      _PlaybackRepository(),
      await openStore(),
      autoplay: false,
      activePlayer: player,
    );
    session.start(0, position: 5);
    await entered.future;
    session.start(0, position: 20);
    firstSeek.complete();
    await pumpEventQueue();

    expect(player.seeks, [_seconds(5), _seconds(20)]);
    expect(player.playedAt, [_seconds(20)]);
  });

  test('mpv resets network probing options for local media', () async {
    final platform = _PropertyPlatform();
    final player = FakePlayer()..platform = platform;
    final repo = _PlaybackRepository(
      planBuilder: (episode, session, _) => PlaybackPlan(
        url: episode == 2
            ? '/downloads/ep2.mp4'
            : 'https://media.test/$session.m3u8',
        session: 'session-$session',
        local: episode == 2,
      ),
    );
    final (session, _) = await _open(
      repo,
      await openStore(),
      activePlayer: player,
    );
    const probe = 'demuxer-lavf-probesize';
    const analyze = 'demuxer-lavf-analyzeduration';
    expect(platform.properties[probe], '2097152');
    expect(platform.properties[analyze], '2');

    await session.play(1);
    expect(platform.properties[probe], '0');
    expect(platform.properties[analyze], '0');

    await session.play(2);
    expect(platform.properties[probe], '2097152');
    expect(platform.properties[analyze], '2');
  });

  testWidgets('next episode preload respects the native retry deadline', (
    tester,
  ) async {
    final repository = _PlaybackRepository();
    var now = DateTime.utc(2026, 12, 1);
    final retryAt = now.add(const Duration(minutes: 2));
    repository.preloadFailure = AppFailure('站源限流', retryAt: retryAt);
    final preloader = PlaybackPreloader(repository, now: () => now);
    addTearDown(preloader.dispose);
    final episode = dramaDetail(_show, count: 2).episodes.last;

    Future<void> prepare() async {
      preloader.prepare(_show, episode);
      await tester.pump(const Duration(seconds: 1));
    }

    await prepare();
    now = retryAt.subtract(const Duration(seconds: 1));
    await prepare();
    expect(repository.preloaded, [2]);

    repository.preloadFailure = null;
    now = retryAt;
    await prepare();
    expect(repository.preloaded, [2, 2]);
    expect(preloader.ready, isTrue);
  });

  test('the next episode waits paused in the standby player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);

    await _settle(player);

    expect(repository.preloaded, [2]);
    expect(session.standbyIndex, 1);
    expect(identical(session.standby, standby), isTrue);
    expect(standby.opened.single.uri, 'https://media.test/2.m3u8');
    expect(standby.state.playing, isFalse);

    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(identical(session.player, standby), isTrue);
    expect(standby.state.playing, isTrue);
    expect(standby.opened, hasLength(1));
    expect(repository.resolved, hasLength(1));
    expect(player.stops, greaterThan(0));
    expect(repository.released, contains('session-1'));
    expect(session.standbyIndex, -1);
  });

  test('jumping elsewhere drops the waiting next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    await session.play(2);

    expect(identical(session.player, player), isTrue);
    expect(session.standbyIndex, -1);
    expect(standby.stops, greaterThan(0));
    expect(repository.released, contains('session-2'));
    expect(repository.resolved.last.episode, 3);
  });

  test('a locked boost survives pausing and switching episodes', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.setBoostLocked(true);
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.togglePlayback();
    await pumpEventQueue();
    expect(session.boosting, isTrue);

    await session.play(1);
    expect(player.rates.last, 2);
    expect(session.boostLocked, isTrue);

    session.setBoostLocked(false);
    await pumpEventQueue();
    expect(player.rates.last, 1);
    expect(session.boosting, isFalse);
  });

  test('holding boosts at once and letting go restores the speed', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.endBoost();
    await pumpEventQueue();
    expect(player.rates.last, 1);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(boostSpeed: 3),
    );
    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 3);
  });

  test(
    'the next episode opens near the end and keeps loading while paused',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      session.togglePlayback();
      player.state = player.state.copyWith(buffer: _seconds(24));
      player.progress(_seconds(20), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);
      expect(session.standbyIndex, -1);

      player.state = player.state.copyWith(buffer: _seconds(64));
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(player.state.playing, isFalse);
      expect(session.standbyIndex, 1);
    },
  );

  test('a paused preopen does not open the next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      store,
      standby: standby,
      autoplay: false,
    );

    await _settle(player);

    expect(repository.preloaded, isEmpty);
    expect(session.standbyIndex, -1);
  });

  test('switching to the waiting episode swaps players at once', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    final switching = session.play(1);

    expect(identical(session.player, standby), isTrue);
    expect(session.ready, isTrue);
    expect(session.paused, isFalse);
    await switching;
    expect(standby.state.playing, isTrue);
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('only buffering that lasts counts as stalled', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    player.buffer(false);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.stalled, isFalse);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(session.stalled, isTrue);
    player.buffer(false);
    expect(session.stalled, isFalse);
  });

  test(
    'paused changes notify listeners on toggle, end, and background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 2);
      final states = <bool>[];
      session.addListener(() => states.add(session.paused));

      session.togglePlayback();
      expect(session.paused, isTrue);
      expect(states, [true]);

      session.togglePlayback();
      expect(session.paused, isFalse);
      expect(states, [true, false]);

      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(session.paused, isTrue);
      expect(states, [true, false, true]);

      session.start(2);
      expect(session.paused, isFalse);
      expect(states, [true, false, true, false]);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(states, [true, false, true, false, true]);
    },
  );

  test(
    'seamless queue player uses decrypted url and auto-transitions without reopen',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(player.opened.single.uri, 'https://media.test/1.m3u8?decrypt=1');

      await _settle(player);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.url, 'https://media.test/2.m3u8?decrypt=1');
      final tag = platform.queued.single.tag;

      platform.emitTransition(tag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.ready, isTrue);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
      expect(store.watched(_show.id)!.episode, 1);
    },
  );

  test(
    'seamless queue player falls back to the native player on failure',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      var created = 0;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () {
          created++;
          return fallback;
        },
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      player.fail('decoder init failed');
      await pumpEventQueue();

      expect(created, 1);
      expect(session.player, same(fallback));
      expect(player.disposed, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(fallback.state.volume, store.playerVolume.clamp(1.0, 100.0));

      fallback.fail('another error');
      await pumpEventQueue();
      expect(created, 1);
    },
  );

  test(
    'failed queue append backs off and a new episode resets the backoff',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform()
        ..enqueueError = StateError('append failed');
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        session.dispose();
      });
      await pumpEventQueue();
      await _settle(player);
      expect(repository.preloaded, hasLength(1));
      player.progress(_seconds(61), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(repository.preloaded, hasLength(1));
      expect(repository.released, contains('session-2'));
      await session.play(1);
      await _settle(player);
      expect(repository.preloaded, hasLength(2));
    },
  );

  test(
    'seamless queue player advances queued next episode on manual next',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      await session.next();
      await pumpEventQueue();

      expect(platform.advanceCalls, 1);
      expect(session.index, 1);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
    },
  );

  test(
    'sleep at episode end clears queued next episode on seamless player',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      session.setSleepTimer(episodeEnd: true);
      await pumpEventQueue();

      expect(platform.clearCalls, greaterThanOrEqualTo(1));
      expect(platform.queued, isEmpty);
      expect(repository.released, contains('session-2'));
    },
  );

  test(
    'toggling background playback saves preference and keeps playing in background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final player = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      var notifications = 0;
      session.addListener(() => notifications++);

      expect(session.backgroundPlayback, isFalse);
      await session.setBackgroundPlayback(true);
      expect(session.backgroundPlayback, isTrue);
      expect(store.playbackPreferences.backgroundPlayback, isTrue);
      expect(notifications, greaterThan(0));

      session.setForeground(false);
      expect(session.paused, isFalse);
      expect(player.state.playing, isTrue);

      session.setForeground(true);
      await session.setBackgroundPlayback(false);
      expect(session.backgroundPlayback, isFalse);
      expect(store.playbackPreferences.backgroundPlayback, isFalse);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(player.state.playing, isFalse);
    },
  );

  test(
    'audio detection clears when a video track, video params, episode switch, or engine fallback arrives',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.setTracks(hasVideo: true, hasAudio: true);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.resize(1080, 1920);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      await session.play(1);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.fail('UNSUPPORTED_VIDEO_TRACK: video/hevc');
      await pumpEventQueue();
      expect(session.player, same(fallback));
      expect(session.audio, isFalse);
    },
  );

  for (final error in [
    'UNSUPPORTED_VIDEO_TRACK: video/hevc',
    'NO_VIDEO_FRAME_RENDERED',
    'ERROR_CODE_DECODER_INIT_FAILED',
  ]) {
    test('non-network ExoPlayer errors fall back to mpv: $error', () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final player = FakePlayer()..platform = FakeSeamlessPlatform();
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      player.fail(error);
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(repository.fallbacks, 0);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
    });
  }

  test(
    'open exception on seamless queue player falls back and clears loading',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.loading, isFalse);
      expect(session.ready, isTrue);
      expect(session.error, isNull);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(player.disposed, isTrue);
    },
  );

  test(
    'fallback opens the current episode even when autoplay is disabled',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
        autoplay: false,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.ready, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.state.playing, isFalse);
    },
  );

  test(
    'unexpected position drop to near zero preserves resume position, saved progress, and relative seeks',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(120), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      player.progress(_seconds(0.5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      final target = session.seekBy(10);
      await pumpEventQueue();
      expect(target, _seconds(130));
      expect(player.seeks.last, _seconds(130));

      player.progress(_seconds(130), duration: _seconds(600));
      expect(await session.seekTo(_seconds(5)), isTrue);
      player.progress(_seconds(5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 5);
      expect(store.watched(_show.id)!.position, 5);
    },
  );

  test(
    'local episodes reuse seamless queue transitions without buffer ahead or loading flicker',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          decryptedUrl: episode == 2
              ? 'http://127.0.0.1:8080/local-cenc-$episode'
              : '',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      var sawLoading = false;
      session.addListener(() {
        if (session.loading) sawLoading = true;
      });

      expect(session.local, isTrue);
      expect(player.opened.single.uri, '/downloads/ep1.mp4');

      player.buffer(true);
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);

      player.buffer(false);
      player.progress(_seconds(98), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.url, 'http://127.0.0.1:8080/local-cenc-2');
      final firstTag = platform.queued.single.tag;

      platform.emitTransition(firstTag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.local, isTrue);
      expect(session.ready, isTrue);
      expect(sawLoading, isFalse);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('local-1'));

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2, 3]);
      expect(platform.queued.last.url, '/downloads/ep3.mp4');

      await session.next();
      await pumpEventQueue();

      expect(platform.advanceCalls, 1);
      expect(session.index, 2);
      expect(session.ready, isTrue);
      expect(sawLoading, isFalse);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('local-2'));
    },
  );

  test(
    'local episodes preopen on standby player without buffer ahead and swap cleanly',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      var sawLoading = false;
      session.addListener(() {
        if (session.loading) sawLoading = true;
      });

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(session.standbyIndex, 1);
      expect(standby.opened.single.uri, '/downloads/ep2.mp4');

      player.finish();
      await pumpEventQueue();

      expect(session.index, 1);
      expect(identical(session.player, standby), isTrue);
      expect(standby.state.playing, isTrue);
      expect(sawLoading, isFalse);
      expect(repository.resolved, hasLength(1));
      expect(repository.released, contains('local-1'));
    },
  );

  test(
    'local episode on single player preloads next episode without buffer ahead',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);

      await session.next();
      expect(session.index, 1);
      expect(repository.resolved, hasLength(1));
      expect(player.opened.last.uri, '/downloads/ep2.mp4');
    },
  );

  test('health timer runs only during active foreground playback', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store, index: 2);

    expect(session.healthTimerActive, isTrue);

    session.togglePlayback();
    expect(session.healthTimerActive, isFalse);

    session.togglePlayback();
    expect(session.healthTimerActive, isTrue);

    session.setForeground(false);
    expect(session.healthTimerActive, isFalse);

    session.setForeground(true);
    expect(session.healthTimerActive, isFalse);

    session.start(2);
    expect(session.healthTimerActive, isTrue);

    player.progress(_seconds(100), duration: _seconds(100));
    player.finish();
    expect(session.healthTimerActive, isFalse);

    repository.resolveFailure = '播放失败';
    await session.retryFromStart();
    expect(session.healthTimerActive, isFalse);

    _close(session);
    await pumpEventQueue();
    expect(session.healthTimerActive, isFalse);
  });

  test('buffer updates trigger preload without re-syncing danmaku', () async {
    final repository = _PlaybackRepository(
      planBuilder: (episode, session, _) => PlaybackPlan(
        url: 'https://media.test/$session.m3u8',
        session: 'session-$session',
        danmakuId: 'dm-$episode',
      ),
    );
    final store = await openStore();
    final player = _BufferPlayer();
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: dramaDetail(_show, count: 3),
      player: player,
      index: 0,
    );
    addTearDown(() {
      if (_closed.add(session)) session.dispose();
    });
    await pumpEventQueue();

    player.progress(_seconds(60), duration: _seconds(100));
    await pumpEventQueue();
    expect(repository.preloaded, isEmpty);

    var danmakuNotifications = 0;
    session.danmaku.addListener(() => danmakuNotifications++);

    player.emitBuffer(_seconds(75));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await pumpEventQueue();

    expect(repository.preloaded, [2]);
    expect(danmakuNotifications, 0);
  });

  test(
    'prepareForExit pauses quietly during exit transition and still saves progress on dispose',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(42), duration: _seconds(100));
      await pumpEventQueue();
      expect(session.healthTimerActive, isTrue);
      expect(store.watched(_show.id), isNull);

      var notifications = 0;
      session.addListener(() => notifications++);

      session.prepareForExit();
      await pumpEventQueue();

      expect(session.exiting, isTrue);
      expect(session.paused, isFalse);
      expect(player.state.playing, isFalse);
      expect(session.healthTimerActive, isFalse);
      expect(notifications, 0);
      expect(store.watched(_show.id), isNull);

      player.fail('transient exit error');
      await pumpEventQueue();

      expect(session.index, 0);
      expect(session.error, isNull);
      expect(notifications, 0);

      _close(session);
      await pumpEventQueue();

      expect(store.watched(_show.id)?.position, 42);
    },
  );

  test(
    'prepareForExit ignores late completion events during exit transition',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(99), duration: _seconds(100));
      await pumpEventQueue();

      session.prepareForExit();
      player.finish();
      await pumpEventQueue();

      expect(session.index, 0);
      expect(player.opened, hasLength(1));
    },
  );

  test(
    'replaying the same episode from zero and editing skip rules mid-playback re-evaluates intro skip',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);
      await session.setAutoSkip(true);
      await session.setSkipRule(introSeconds: 15);

      player.progress(_seconds(2), duration: _seconds(100));
      await pumpEventQueue();
      expect(player.seeks, [_seconds(15)]);

      await session.play(0, position: 0);
      await pumpEventQueue();
      player.progress(_seconds(1), duration: _seconds(100));
      await pumpEventQueue();
      expect(player.seeks, [_seconds(15), _seconds(15)]);

      await session.setSkipRule(introSeconds: 25);
      await pumpEventQueue();
      expect(player.seeks, [_seconds(15), _seconds(15), _seconds(25)]);
    },
  );

  test(
    'AB loop works inside outro window and resets cleanly on replay',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);
      await session.setAutoSkip(true);
      await session.setSkipRule(outroSeconds: 10);

      player.progress(_seconds(91), duration: _seconds(100));
      await pumpEventQueue();
      expect(session.index, 1);

      await session.play(0, position: 85);
      await pumpEventQueue();
      await session.setAutoSkip(false);
      player.progress(_seconds(88), duration: _seconds(100));
      await pumpEventQueue();
      session.markLoopA();
      player.progress(_seconds(94), duration: _seconds(100));
      await pumpEventQueue();
      expect(await session.markLoopB(), isTrue);

      final seeksBefore = player.seeks.length;
      await session.setAutoSkip(true);
      await pumpEventQueue();
      expect(session.index, 0);
      expect(player.seeks.length, greaterThan(seeksBefore));
      expect(player.seeks.last, _seconds(88));

      final seeksAfterFirstLoop = player.seeks.length;
      player.progress(_seconds(95), duration: _seconds(100));
      await pumpEventQueue();
      expect(session.index, 0);
      expect(player.seeks.length, greaterThan(seeksAfterFirstLoop));
      expect(player.seeks.last, _seconds(88));

      await session.setLoopMode(PlaybackLoop.sequential);
      player.progress(_seconds(92), duration: _seconds(100));
      await pumpEventQueue();
      expect(session.index, 1);
    },
  );

  test(
    'ShaderAssetCache does not cache failures and recreates deleted shader files',
    () async {
      final root = await Directory.systemTemp.createTemp('shader-cache-test-');
      addTearDown(() => root.delete(recursive: true));
      var failLoad = true;
      var loads = 0;
      var dirCount = 0;
      final cache = ShaderAssetCache(
        loadAsset: (name) async {
          loads++;
          if (failLoad) throw StateError('asset load failed');
          return Uint8List.fromList('//!HOOK $name'.codeUnits);
        },
        createDirectory: () async {
          dirCount++;
          final dir = Directory('${root.path}/dir-$dirCount');
          await dir.create(recursive: true);
          return dir;
        },
      );

      await expectLater(cache.resolve('Sharpen.glsl'), throwsStateError);
      failLoad = false;

      final firstPath = await cache.resolve('Sharpen.glsl');
      expect(await File(firstPath).exists(), isTrue);
      expect(loads, 2);
      expect(await cache.resolve('Sharpen.glsl'), firstPath);
      expect(loads, 2);

      await File(firstPath).parent.delete(recursive: true);
      expect(await File(firstPath).exists(), isFalse);

      final recoveredPath = await cache.resolve('Sharpen.glsl');
      expect(recoveredPath, isNot(firstPath));
      expect(await File(recoveredPath).exists(), isTrue);
      expect(loads, 3);
      expect(dirCount, 2);
    },
  );
}
