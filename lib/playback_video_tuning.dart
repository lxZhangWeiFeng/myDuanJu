import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'app_device.dart';
import 'playback_preferences.dart';

bool allowsVideoEnhancement(int width, {int height = 0}) =>
    width > 0 && width < 1280 && !(width >= 1080 && height >= 1080);

class FrameDropGuard {
  int? _count;
  int _badSeconds = 0;

  bool sample(int? count) {
    final last = _count;
    _count = count;
    if (count == null || last == null || count - last < 5) {
      _badSeconds = 0;
    } else {
      _badSeconds++;
    }
    return _badSeconds >= 3;
  }
}

enum VideoTuningFallback { power, frames, unavailable }

class PlaybackVideoTuning {
  PlaybackVideoTuning(this.onFallback);

  final void Function(VideoTuningFallback) onFallback;
  NativePlayer? _native;
  VideoEnhancement _mode = VideoEnhancement.off;
  bool _playing = false;
  bool _tripped = false;
  bool _checking = false;
  bool _closed = false;
  int _epoch = 0;
  Timer? _timer;
  FrameDropGuard _drops = FrameDropGuard();
  VideoEnhancement _applied = VideoEnhancement.off;
  Future<void> _operations = Future.value();

  void update(
    Player player,
    VideoEnhancement requested, {
    required int width,
    required int height,
    required bool playing,
  }) {
    if (_closed) return;
    if (_playing != playing) _drops.sample(null);
    _playing = playing;
    final platform = player.platform;
    final candidate =
        platform is NativePlayer &&
            allowsVideoEnhancement(width, height: height)
        ? requested
        : VideoEnhancement.off;
    final target = platform is NativePlayer ? platform : null;
    if (requested == VideoEnhancement.off) _tripped = false;
    if (identical(_native, target) && _mode == candidate) return;
    _timer?.cancel();
    final epoch = ++_epoch;
    final previous = _native;
    _native = target;
    _mode = candidate;
    _drops = FrameDropGuard();
    if (previous != null) {
      unawaited(_setShaders(previous, VideoEnhancement.off));
    }
    if (candidate == VideoEnhancement.off || _tripped) return;
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_check(epoch)),
    );
    unawaited(_check(epoch));
  }

  Future<void> reset() {
    _timer?.cancel();
    _epoch++;
    _mode = VideoEnhancement.off;
    _tripped = false;
    _drops = FrameDropGuard();
    final previous = _native;
    _native = null;
    return previous == null
        ? _operations
        : _setShaders(previous, VideoEnhancement.off);
  }

  Future<void> _check(int epoch) async {
    final player = _native;
    if (_checking || player == null || epoch != _epoch || _tripped) return;
    _checking = true;
    try {
      final power = await _batterySaver();
      if (epoch != _epoch) return;
      if (power) {
        await _fallback(player, epoch, VideoTuningFallback.power);
        return;
      }
      final mode = _mode;
      if (_applied != mode) await _setShaders(player, mode, epoch);
      if (epoch != _epoch || !_playing) return;
      final counts = await Future.wait([
        player.getProperty('frame-drop-count'),
        player.getProperty('decoder-frame-drop-count'),
      ]);
      if (epoch != _epoch || !_playing) return;
      final a = int.tryParse(counts[0]);
      final b = int.tryParse(counts[1]);
      if (_drops.sample(a == null && b == null ? null : (a ?? 0) + (b ?? 0))) {
        await _fallback(player, epoch, VideoTuningFallback.frames);
      }
    } catch (_) {
      if (epoch == _epoch) {
        await _fallback(player, epoch, VideoTuningFallback.unavailable);
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _fallback(
    NativePlayer player,
    int epoch,
    VideoTuningFallback reason,
  ) async {
    _tripped = true;
    _timer?.cancel();
    await _setShaders(player, VideoEnhancement.off);
    if (epoch == _epoch) onFallback(reason);
  }

  Future<void> _setShaders(
    NativePlayer player,
    VideoEnhancement mode, [
    int? epoch,
  ]) {
    Future<void> apply() async {
      if (epoch != null && epoch != _epoch) return;
      if (mode == VideoEnhancement.off && _applied == mode) return;
      final paths = await Future.wait(_shaders(mode).map(_path));
      if (epoch != null && epoch != _epoch) return;
      _applied = VideoEnhancement.off;
      await player.command(['change-list', 'glsl-shaders', 'clr', '']);
      if (paths.isEmpty) return;
      _applied = mode;
      for (final path in paths) {
        await player.command(['change-list', 'glsl-shaders', 'append', path]);
      }
    }

    final next = _operations.then((_) => apply());
    _operations = next.catchError((Object _) {});
    return mode == VideoEnhancement.off ? _operations : next;
  }

  void dispose() {
    _closed = true;
    _epoch++;
    _timer?.cancel();
  }
}

List<String> _shaders(VideoEnhancement mode) => switch (mode) {
  VideoEnhancement.off => const [],
  VideoEnhancement.sharpen => const ['Sharpen.glsl'],
  VideoEnhancement.fast => const [
    'Anime4K_Restore_CNN_S.glsl',
    'Anime4K_Upscale_CNN_x2_S.glsl',
  ],
  VideoEnhancement.standard => const [
    'Anime4K_Clamp_Highlights.glsl',
    'Anime4K_Restore_CNN_M.glsl',
    'Anime4K_Upscale_CNN_x2_S.glsl',
  ],
};

class ShaderAssetCache {
  ShaderAssetCache({
    Future<Uint8List> Function(String name)? loadAsset,
    Future<Directory> Function()? createDirectory,
  }) : _loadAsset = loadAsset ?? _loadBundledShader,
       _createDirectory = createDirectory ?? _createTempShaderDirectory;

  final Future<Uint8List> Function(String name) _loadAsset;
  final Future<Directory> Function() _createDirectory;
  Future<Directory>? _directory;
  final _inflight = <String, Future<String>>{};
  final _paths = <String, String>{};

  Future<Directory> _ensureDirectory() async {
    final existing = _directory;
    if (existing != null) {
      try {
        final dir = await existing;
        if (await dir.exists()) return dir;
      } catch (_) {}
      if (identical(_directory, existing)) _directory = null;
    }
    final created = _createDirectory();
    _directory = created;
    try {
      return await created;
    } catch (_) {
      if (identical(_directory, created)) _directory = null;
      rethrow;
    }
  }

  Future<String> resolve(String name) async {
    final cached = _paths[name];
    if (cached != null) {
      final file = File(cached);
      if (await file.exists() && await file.length() > 0) {
        return cached;
      }
      _paths.remove(name);
    }
    final active = _inflight[name];
    if (active != null) return active;
    final future = _write(name);
    _inflight[name] = future;
    try {
      final path = await future;
      _paths[name] = path;
      return path;
    } finally {
      if (identical(_inflight[name], future)) {
        _inflight.remove(name);
      }
    }
  }

  Future<String> _write(String name) async {
    final data = await _loadAsset(name);
    if (data.isEmpty) {
      throw StateError('empty shader asset: $name');
    }
    final dir = await _ensureDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(data, flush: true);
    return file.path;
  }
}

Future<Uint8List> _loadBundledShader(String name) async {
  final data = await rootBundle.load('assets/shaders/$name');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<Directory> _createTempShaderDirectory() =>
    Directory.systemTemp.createTemp('guoapp-shaders-');

final _shaderCache = ShaderAssetCache();

Future<String> _path(String name) => _shaderCache.resolve(name);

DateTime? _lastPowerRead;
Future<bool>? _power;

Future<bool> _batterySaver() {
  final now = DateTime.now();
  if (_lastPowerRead == null ||
      now.difference(_lastPowerRead!) >= const Duration(seconds: 2)) {
    _lastPowerRead = now;
    _power = _readPower();
  }
  return _power!;
}

Future<bool> _readPower() async {
  if (!Platform.isLinux) {
    final power = await AppDevice.playbackPower();
    return power.batterySaver || power.lowMemory;
  }
  Process? process;
  try {
    process = await Process.start('busctl', const [
      '--system',
      '--timeout=1s',
      'get-property',
      'net.hadess.PowerProfiles',
      '/net/hadess/PowerProfiles',
      'net.hadess.PowerProfiles',
      'ActiveProfile',
    ]);
    final output = process.stdout.transform(utf8.decoder).join();
    unawaited(process.stderr.drain<void>());
    final result = await output.timeout(const Duration(seconds: 2));
    return result.contains('"power-saver"');
  } catch (_) {
    return false;
  } finally {
    process?.kill();
  }
}
