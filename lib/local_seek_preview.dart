import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'core_bridge.dart';
import 'media_pipeline.dart';
import 'models.dart';
import 'seek_preview_image.dart';

const localPreviewSide = 8;
const localPreviewGrid = PreviewGrid(localPreviewSide, localPreviewSide);

Future<File?> _cacheFile(String video, String user) async {
  if (!path.isAbsolute(video)) return null;
  final stat = await File(video).stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
  final key = sha256.convert(
    utf8.encode(
      jsonEncode([
        user,
        video,
        stat.size,
        stat.modified.microsecondsSinceEpoch,
      ]),
    ),
  );
  final cache = await getApplicationCacheDirectory();
  return File(path.join(cache.path, 'seek-v1', '$key.jpg'));
}

Future<Uint8List?> readLocalSeekPreview(String video, String user) async {
  final file = await _cacheFile(video, user);
  if (file == null) return null;
  return _readPreviewBytes(file);
}

Future<Uint8List?> _readPreviewBytes(File file) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file ||
      stat.size < 3 ||
      stat.size > SeekSheet.maxBytes) {
    return null;
  }
  final handle = await file.open();
  try {
    return await handle.read(stat.size);
  } finally {
    await handle.close();
  }
}

Future<bool> _validPreview(File file) async {
  final bytes = await _readPreviewBytes(file);
  if (bytes == null) return false;
  final sheet = await SeekSheet.decode(bytes, localPreviewGrid);
  sheet?.image.dispose();
  return sheet != null;
}

class LocalPreviewGenerator {
  LocalPreviewGenerator(this.repository, this.user, {MediaExecutor? executor})
    : _executor = executor ?? FFmpegExecutor();

  final AppRepository repository;
  final String user;
  final MediaExecutor _executor;
  static LocalPreviewGenerator? _active;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  static void stopForPlayback() => _active?.cancel();

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (_active == this) {
      unawaited(_executor.cancel().catchError((Object _) {}));
    }
  }

  static List<String> arguments(String input, String output, int durationMs) {
    const frames = localPreviewSide * localPreviewSide;
    return [
      '-threads',
      '1',
      '-filter_threads',
      '1',
      '-i',
      input,
      '-map',
      '0:v:0',
      '-an',
      '-sn',
      '-dn',
      '-vf',
      'fps=${frames * 1000}/$durationMs:start_time=0:round=up,'
          'scale=128:128:force_original_aspect_ratio=decrease:force_divisible_by=2,'
          'setsar=1,tile=${localPreviewSide}x$localPreviewSide',
      '-frames:v',
      '1',
      '-threads',
      '1',
      '-c:v',
      'mjpeg',
      '-pix_fmt',
      'yuvj420p',
      '-q:v',
      '7',
      '-f',
      'image2',
      '-update',
      '1',
      output,
    ];
  }

  Future<bool> generate(DownloadJob job) async {
    if (_cancelled || _active != null || job.episode.audio) return false;
    _active = this;
    PlaybackPlan? plan;
    File? temporary;
    try {
      plan = await repository.localPlayback(job.drama, job.episode);
      if (_cancelled ||
          plan == null ||
          !plan.local ||
          plan.decryptionKey.isNotEmpty) {
        return false;
      }
      final target = await _cacheFile(plan.url, user);
      if (target == null || _cancelled) return false;
      if (await _validPreview(target)) return !_cancelled;
      if (_cancelled) return false;
      var durationMs = job.durationMs;
      if (durationMs <= 0) {
        final probe = await _executor.probe(plan.url);
        if (!probe.duration.isFinite || probe.videoCodec.isEmpty) return false;
        durationMs = (probe.duration * 1000).round();
      }
      if (_cancelled || durationMs <= 0 || durationMs > 86400000) return false;
      await target.parent.create(recursive: true);
      if (_cancelled) return false;
      temporary = File('${target.path}.part');
      await _executor.run(arguments(plan.url, temporary.path, durationMs));
      if (_cancelled) return false;
      if (!await _validPreview(temporary) || _cancelled) return false;
      await temporary.rename(target.path);
      temporary = null;
      return true;
    } finally {
      final leftover = temporary;
      if (leftover != null) {
        await leftover.delete().catchError((Object _) => leftover);
      }
      if (plan != null && plan.session.isNotEmpty) {
        unawaited(repository.release(plan.session).catchError((Object _) {}));
      }
      _active = null;
    }
  }

  Future<void> trimCache() async {
    if (_cancelled) return;
    final cache = await getApplicationCacheDirectory();
    final directory = Directory(path.join(cache.path, 'seek-v1'));
    if (!await directory.exists()) return;
    final files = <(File, FileStat)>[];
    var bytes = 0;
    await for (final entry in directory.list(followLinks: false)) {
      if (cancelled) return;
      if (entry is! File) continue;
      final stat = await entry.stat();
      if (entry.path.endsWith('.part') &&
          DateTime.now().difference(stat.modified) > const Duration(hours: 1)) {
        await entry.delete();
      }
      if (!entry.path.endsWith('.jpg')) continue;
      files.add((entry, stat));
      bytes += stat.size;
    }
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in files) {
      if (cancelled || bytes <= 32 * 1024 * 1024) return;
      await file.delete();
      bytes -= stat.size;
    }
  }
}
