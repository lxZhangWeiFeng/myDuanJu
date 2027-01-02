import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'app_language.dart';

abstract class SeamlessQueuePlayer {
  Stream<({String tag, bool auto})> get onQueueTransition;
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
  });
  Future<void> clearNextItem();
  Future<bool> advanceNextItem({bool play = true});
  Future<int?> networkSpeedBytesPerSecond();
  Future<Map<String, Object?>?> videoDiagnostics();
}

class AndroidExoPlayer extends PlatformPlayer implements SeamlessQueuePlayer {
  AndroidExoPlayer({
    required super.configuration,
    this.software = false,
    this.lowMemory = false,
    this.channelMode = false,
  }) {
    _ensureHandler();
    unawaited(_initialize());
  }

  static const _channel = MethodChannel('duanju/exoplayer');
  static final _instances = <int, AndroidExoPlayer>{};
  static var _handlerBound = false;

  static void _ensureHandler() {
    if (_handlerBound) return;
    _handlerBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'event') return;
      final arguments = call.arguments;
      if (arguments is! Map) return;
      final id = arguments['id'];
      if (id is! int) return;
      _instances[id]?._onEvent(arguments);
    });
  }

  final bool software;
  final bool lowMemory;
  final bool channelMode;
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);
  final ValueNotifier<bool> hasVideoFrame = ValueNotifier<bool>(false);
  final ValueNotifier<Rect> videoCrop = ValueNotifier<Rect>(
    const Rect.fromLTRB(0, 0, 1, 1),
  );
  final _transitionController =
      StreamController<({String tag, bool auto})>.broadcast();

  int? _id;
  bool _disposed = false;
  bool _ready = false;
  Object? _initError;

  @override
  Stream<({String tag, bool auto})> get onQueueTransition =>
      _transitionController.stream;

  Future<void> _initialize() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('create', {
        'software': software,
        'lowMemory': lowMemory,
        'channelMode': channelMode,
      });
      if (_disposed) {
        final createdId = result?['id'];
        if (createdId is int) {
          unawaited(
            _channel
                .invokeMethod<void>('dispose', {'id': createdId})
                .catchError((Object _) {}),
          );
        }
        return;
      }
      final id = result?['id'] as int?;
      final texture = (result?['textureId'] as num?)?.toInt();
      if (id == null || texture == null) {
        throw StateError(tr('无法初始化 ExoPlayer'));
      }
      _id = id;
      _instances[id] = this;
      textureId.value = texture;
      _ready = true;
      if (!completer.isCompleted) completer.complete();
      configuration.ready?.call();
    } catch (error, stack) {
      _initError = error;
      if (!completer.isCompleted) {
        if (_disposed) {
          completer.complete();
        } else {
          completer.completeError(error, stack);
        }
      }
      if (!_disposed) {
        errorController.add(tr('ExoPlayer 初始化失败: {0}', [error]));
      }
    }
  }

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      if (_disposed && error.code == 'missing_player') return null;
      rethrow;
    }
  }

  Future<int?> _requireId() async {
    if (_disposed) return null;
    if (!_ready) {
      try {
        await completer.future;
      } catch (_) {
        return null;
      }
    }
    return _disposed ? null : _id;
  }

  void _onEvent(Map<Object?, Object?> event) {
    if (_disposed) return;
    switch (event['type']) {
      case 'state':
        final playing = event['playing'] == true;
        final completed = event['completed'] == true;
        final buffering = event['buffering'] == true;
        final position = Duration(
          milliseconds: (event['positionMs'] as num? ?? 0).toInt(),
        );
        final buffer = Duration(
          milliseconds: (event['bufferedMs'] as num? ?? 0).toInt(),
        );
        final duration = Duration(
          milliseconds: (event['durationMs'] as num? ?? 0).toInt(),
        );
        state = state.copyWith(
          playing: playing,
          completed: completed,
          buffering: buffering,
          position: position,
          buffer: buffer,
          duration: duration,
        );
        playingController.add(playing);
        completedController.add(completed);
        bufferingController.add(buffering);
        positionController.add(position);
        bufferController.add(buffer);
        durationController.add(duration);
      case 'progress':
        final position = Duration(
          milliseconds: (event['positionMs'] as num? ?? 0).toInt(),
        );
        final buffer = Duration(
          milliseconds: (event['bufferedMs'] as num? ?? 0).toInt(),
        );
        final duration = Duration(
          milliseconds: (event['durationMs'] as num? ?? 0).toInt(),
        );
        final durationChanged = duration != state.duration;
        final bufferChanged = buffer != state.buffer;
        final positionChanged = position != state.position;
        if (!durationChanged && !bufferChanged && !positionChanged) return;
        state = state.copyWith(
          position: position,
          buffer: buffer,
          duration: duration,
        );
        if (durationChanged) durationController.add(duration);
        if (bufferChanged) bufferController.add(buffer);
        if (positionChanged) positionController.add(position);
      case 'playbackState':
        final buffering = event['buffering'] == true;
        final completed = event['completed'] == true;
        final playing = event['playing'] == true;
        final bufferingChanged = buffering != state.buffering;
        final completedChanged = completed != state.completed;
        final playingChanged = playing != state.playing;
        if (!bufferingChanged && !completedChanged && !playingChanged) return;
        state = state.copyWith(
          buffering: buffering,
          completed: completed,
          playing: playing,
        );
        if (bufferingChanged) bufferingController.add(buffering);
        if (playingChanged) playingController.add(playing);
        if (completedChanged) completedController.add(completed);
      case 'playing':
        final playing = event['playing'] == true;
        if (playing == state.playing) return;
        state = state.copyWith(playing: playing);
        playingController.add(playing);
      case 'videoCrop':
        final left = (event['left'] as num? ?? 0.0).toDouble().clamp(0.0, 0.99);
        final top = (event['top'] as num? ?? 0.0).toDouble().clamp(0.0, 0.99);
        final right = (event['right'] as num? ?? 1.0).toDouble().clamp(
          left + 0.01,
          1.0,
        );
        final bottom = (event['bottom'] as num? ?? 1.0).toDouble().clamp(
          top + 0.01,
          1.0,
        );
        videoCrop.value = Rect.fromLTRB(left, top, right, bottom);
      case 'videoSize':
        final width = (event['width'] as num? ?? 0).toInt();
        final height = (event['height'] as num? ?? 0).toInt();
        final rotation = (event['rotation'] as num? ?? 0).toInt();
        if (width <= 0 || height <= 0) return;
        final params = VideoParams(
          w: width,
          h: height,
          dw: width,
          dh: height,
          rotate: rotation,
        );
        state = state.copyWith(
          width: width,
          height: height,
          videoParams: params,
        );
        widthController.add(width);
        heightController.add(height);
        videoParamsController.add(params);
      case 'tracks':
        List<Map> rows(String key) =>
            (event[key] as List? ?? const []).whereType<Map>().toList();
        String? selected(String key) =>
            rows(key).where((row) => row['selected'] == true).firstOrNull?['id']
                as String?;
        final tracks = Tracks(
          video: [
            VideoTrack.auto(),
            VideoTrack.no(),
            for (final row in rows('video'))
              VideoTrack(
                row['id'] as String,
                row['title'] as String?,
                row['language'] as String?,
                codec: row['codec'] as String?,
              ),
          ],
          audio: [
            AudioTrack.auto(),
            AudioTrack.no(),
            for (final row in rows('audio'))
              AudioTrack(
                row['id'] as String,
                row['title'] as String?,
                row['language'] as String?,
                codec: row['codec'] as String?,
              ),
          ],
          subtitle: [
            SubtitleTrack.auto(),
            SubtitleTrack.no(),
            for (final row in rows('subtitle'))
              SubtitleTrack(
                row['id'] as String,
                row['title'] as String?,
                row['language'] as String?,
                codec: row['codec'] as String?,
              ),
          ],
        );
        final track = Track(
          video: tracks.video.firstWhere(
            (track) => track.id == selected('video'),
            orElse: VideoTrack.auto,
          ),
          audio: event['audioDisabled'] == true
              ? AudioTrack.no()
              : tracks.audio.firstWhere(
                  (track) => track.id == selected('audio'),
                  orElse: AudioTrack.auto,
                ),
          subtitle: event['subtitleDisabled'] == true
              ? SubtitleTrack.no()
              : tracks.subtitle.firstWhere(
                  (track) => track.id == selected('subtitle'),
                  orElse: SubtitleTrack.auto,
                ),
        );
        state = state.copyWith(tracks: tracks, track: track);
        tracksController.add(tracks);
        trackController.add(track);
      case 'subtitle':
        final lines = (event['lines'] as List? ?? const [])
            .whereType<String>()
            .toList();
        state = state.copyWith(subtitle: lines);
        subtitleController.add(lines);
      case 'rate':
        final rate = (event['rate'] as num? ?? 1.0).toDouble();
        if (rate == state.rate) return;
        state = state.copyWith(rate: rate);
        rateController.add(rate);
      case 'volume':
        final volume = (event['volume'] as num? ?? 100.0).toDouble();
        if (volume == state.volume) return;
        state = state.copyWith(volume: volume);
        volumeController.add(volume);
      case 'transition':
        final tag = event['tag'] as String? ?? '';
        final auto = event['auto'] == true;
        if (tag.isNotEmpty) {
          state = state.copyWith(
            completed: false,
            position: Duration.zero,
            duration: Duration.zero,
            buffer: Duration.zero,
          );
          completedController.add(false);
          durationController.add(Duration.zero);
          bufferController.add(Duration.zero);
          positionController.add(Duration.zero);
          _transitionController.add((tag: tag, auto: auto));
        }
      case 'firstFrame':
        if (!hasVideoFrame.value) {
          hasVideoFrame.value = true;
        }
      case 'error':
        final message = event['message'] as String? ?? tr('播放出错');
        errorController.add(message);
    }
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final id = await _requireId();
    if (id == null) {
      if (_disposed) return;
      throw _initError ?? StateError(tr('无法初始化 ExoPlayer'));
    }
    final Media media;
    if (playable is Media) {
      media = playable;
    } else if (playable is Playlist && playable.medias.isNotEmpty) {
      media =
          playable.medias[playable.index.clamp(0, playable.medias.length - 1)];
    } else {
      return;
    }
    final tag = media.extras?['tag']?.toString();
    hasVideoFrame.value = false;
    await _invoke<void>('open', {
      'id': id,
      'url': media.uri,
      'headers': media.httpHeaders ?? const <String, String>{},
      'startMs': media.start?.inMilliseconds ?? 0,
      'play': play,
      'tag': tag,
    });
  }

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
  }) async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('setNext', {
      'id': id,
      'url': url,
      'headers': headers,
      'tag': tag,
    });
  }

  @override
  Future<void> clearNextItem() async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('clearNext', {'id': id});
  }

  @override
  Future<bool> advanceNextItem({bool play = true}) async {
    final id = await _requireId();
    if (id == null) return false;
    return await _invoke<bool>('advanceNext', {'id': id, 'play': play}) ??
        false;
  }

  @override
  Future<int?> networkSpeedBytesPerSecond() async {
    final id = await _requireId();
    if (id == null) return null;
    final value = await _invoke<num>('networkSpeed', {'id': id});
    return value?.toInt();
  }

  @override
  Future<Map<String, Object?>?> videoDiagnostics() async {
    final id = await _requireId();
    if (id == null) return null;
    try {
      return await _channel.invokeMapMethod<String, Object?>('diagnostics', {
        'id': id,
      });
    } on PlatformException catch (error) {
      if (_disposed && error.code == 'missing_player') return null;
      rethrow;
    }
  }

  Future<void> setProgressInterval(Duration interval) async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('setProgressInterval', {
      'id': id,
      'intervalMs': interval.inMilliseconds,
    });
  }

  @override
  Future<void> play() async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('play', {'id': id});
  }

  @override
  Future<void> pause() async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('pause', {'id': id});
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> stop() async {
    hasVideoFrame.value = false;
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('stop', {'id': id});
  }

  @override
  Future<void> seek(Duration duration) async {
    final id = await _requireId();
    if (id == null) return;
    final target = duration < Duration.zero ? Duration.zero : duration;
    state = state.copyWith(position: target);
    positionController.add(target);
    await _invoke<void>('seek', {
      'id': id,
      'positionMs': target.inMilliseconds,
    });
  }

  @override
  Future<void> setRate(double rate) async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('setRate', {'id': id, 'rate': rate});
  }

  @override
  Future<void> setVolume(double volume) async {
    final id = await _requireId();
    if (id == null) return;
    await _invoke<void>('setVolume', {'id': id, 'volume': volume});
  }

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) async {
    final id = await _requireId();
    if (id == null) return;
    state = state.copyWith(playlistMode: playlistMode);
    playlistModeController.add(playlistMode);
    await _invoke<void>('setRepeatMode', {
      'id': id,
      'mode': playlistMode.name,
      'single': playlistMode == PlaylistMode.single,
    });
  }

  @override
  Future<void> setShuffle(bool shuffle) async {}

  @override
  Future<void> setAudioDevice(AudioDevice audioDevice) async {}

  @override
  Future<void> setVideoTrack(VideoTrack track) async {}

  @override
  Future<void> setAudioTrack(AudioTrack track) =>
      _setTrack('setAudioTrack', track.id);

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) =>
      _setTrack('setSubtitleTrack', track.id);

  Future<void> _setTrack(String method, String track) async {
    final id = await _requireId();
    if (id != null) {
      await _invoke<void>(method, {'id': id, 'track': track});
    }
  }

  @override
  Future<int> get handle async => (await _requireId()) ?? 0;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (!completer.isCompleted) completer.complete();
    final id = _id;
    _id = null;
    if (id != null) {
      _instances.remove(id);
      try {
        await _channel.invokeMethod<void>('dispose', {'id': id});
      } catch (_) {}
    }
    hasVideoFrame.value = false;
    textureId.value = null;
    videoCrop.value = const Rect.fromLTRB(0, 0, 1, 1);
    await _transitionController.close();
    await super.dispose();
  }
}
