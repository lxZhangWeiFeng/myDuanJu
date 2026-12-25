import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'app_language.dart';
import 'core_bridge.dart';
import 'media_pipeline.dart';
import 'models.dart';

String episodeRanges(List<int> numbers) {
  final parts = <String>[];
  for (var i = 0; i < numbers.length; i++) {
    final start = numbers[i];
    while (i + 1 < numbers.length && numbers[i + 1] == numbers[i] + 1) {
      i++;
    }
    parts.add(start == numbers[i] ? '$start' : '$start-${numbers[i]}');
  }
  return parts.join(tr('、'));
}

String safeFileName(String title) {
  final name = title
      .replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*]'), '_')
      .trim();
  return name.isEmpty ? tr('未命名') : name;
}

String mergeFileName(String title, List<int> numbers) {
  final ranges = episodeRanges(numbers);
  final episodes = ranges.length <= 40
      ? tr('第{0}集', [ranges])
      : tr('第{0}-{1}集等{2}集', [numbers.first, numbers.last, numbers.length]);
  return '${safeFileName(title)} $episodes.mp4';
}

String _normalizeSar(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty || text == '0:1' ? '1:1' : text;
}

String _videoSignature(MediaProbe probe) => [
  for (final key in const [
    'codec_name',
    'profile',
    'width',
    'height',
    'pix_fmt',
  ])
    probe.video[key],
  _normalizeSar(probe.video['sample_aspect_ratio']),
].join('|');

Map<String, dynamic> _audioStream(MediaProbe probe) => probe.streams.firstWhere(
  (stream) => stream['codec_type'] == 'audio',
  orElse: () => {},
);

String _audioSignature(Map<String, dynamic> audio) {
  if (audio.isEmpty) return '';
  return [
    for (final key in const [
      'codec_name',
      'profile',
      'sample_rate',
      'channels',
    ])
      audio[key],
  ].join('|');
}

int _positiveInt(Object? value, int fallback) {
  final parsed = int.tryParse('${value ?? ''}'.trim());
  return parsed != null && parsed > 0 ? parsed : fallback;
}

bool _isAacLc(Map<String, dynamic> audio) =>
    audio['codec_name'] == 'aac' && audio['profile'] == 'LC';

({int sampleRate, int channels}) _pickAudioTarget(
  List<Map<String, dynamic>> streams,
) {
  final preferred = streams.where(_isAacLc).toList();
  final source = preferred.isNotEmpty ? preferred : streams;
  final counts = <({int sampleRate, int channels}), int>{};
  for (final audio in source) {
    final target = (
      sampleRate: _positiveInt(audio['sample_rate'], 44100),
      channels: _positiveInt(audio['channels'], 2),
    );
    counts[target] = (counts[target] ?? 0) + 1;
  }
  var best = (sampleRate: 44100, channels: 2);
  var maxCount = -1;
  counts.forEach((target, count) {
    if (count > maxCount) {
      best = target;
      maxCount = count;
    }
  });
  return best;
}

String _concatLine(String file) {
  if (file.contains('\n') || file.contains('\r')) {
    throw AppFailure(tr('文件路径不能包含换行'));
  }
  return "file '${file.replaceAll("'", "'\\''")}'";
}

class DownloadMerge extends ChangeNotifier {
  DownloadMerge(this.repository, {MediaExecutor? executor})
    : executor = executor ?? FFmpegExecutor();

  final AppRepository repository;
  final MediaExecutor executor;
  String status = tr('读取分集');
  double? progress;
  String fileName = '';
  final _files = <String>[];
  final _durations = <double>[];
  final _probes = <MediaProbe>[];
  List<int> _subtitleIndexes = const [];
  int _inputBytes = 0;
  final _audioNormalize = <int>[];
  int _audioSampleRate = 44100;
  int _audioChannels = 2;
  double _duration = 0;
  bool _cancelled = false, _disposed = false;

  bool get cancelled => _cancelled;

  static List<String> arguments(
    String list,
    String output, {
    required bool faststart,
    Iterable<int> subtitleIndexes = const [],
  }) => [
    '-f',
    'concat',
    '-safe',
    '0',
    '-i',
    list,
    '-map',
    '0:v:0?',
    '-map',
    '0:a?',
    '-c',
    'copy',
    ...textSubtitleArguments(subtitleIndexes),
    if (faststart) ...['-movflags', '+faststart'],
    '-f',
    'mp4',
    output,
  ];

  static List<String> normalizeAudioArguments(
    String input,
    String output, {
    required int sampleRate,
    required int channels,
    Iterable<int> subtitleIndexes = const [],
  }) => [
    '-i',
    input,
    '-map',
    '0:v:0?',
    '-map',
    '0:a?',
    ...textSubtitleArguments(subtitleIndexes),
    '-c:v',
    'copy',
    '-c:a',
    'aac',
    '-profile:a',
    'aac_low',
    '-ar',
    '$sampleRate',
    '-ac',
    '$channels',
    '-f',
    'mp4',
    output,
  ];

  Future<void> prepare(List<DownloadJob> selected) async {
    final jobs = List<DownloadJob>.of(selected)
      ..sort((a, b) => a.episode.number.compareTo(b.episode.number));
    final numbers = [for (final job in jobs) job.episode.number];
    if (jobs.length < 2) throw AppFailure(tr('至少选择 2 集'));
    fileName = mergeFileName(jobs.first.drama.title, numbers);
    final videoGroups = <String, List<int>>{};
    final audioGroups = <String, List<int>>{};
    final audioStreams = <Map<String, dynamic>>[];
    final withAudio = <int>[];
    final withoutAudio = <int>[];
    for (final job in jobs) {
      _check();
      final plan = await repository.localPlayback(job.drama, job.episode);
      if (plan == null || !plan.local) {
        throw AppFailure(tr('第 {0} 集没有完整的本地文件', [job.episode.number]));
      }
      final probe = await executor.probe(plan.url);
      final audio = _audioStream(probe);
      _probes.add(probe);
      try {
        _inputBytes += await File(plan.url).length();
      } catch (_) {
        _inputBytes += job.bytes;
      }
      _files.add(plan.url);
      _durations.add(probe.duration);
      _duration += probe.duration;
      audioStreams.add(audio);
      (videoGroups[_videoSignature(probe)] ??= []).add(job.episode.number);
      final allAudio = probe.streams.where(
        (stream) => stream['codec_type'] == 'audio',
      );
      (audioGroups[allAudio.map(_audioSignature).join('||')] ??= []).add(
        job.episode.number,
      );
      if (audio.isEmpty) {
        withoutAudio.add(job.episode.number);
      } else {
        withAudio.add(job.episode.number);
      }
      progress = _files.length / jobs.length;
      _notify();
    }
    _check();
    if (videoGroups.length > 1) {
      final ordered = videoGroups.values.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      final others = [for (final group in ordered.skip(1)) ...group]..sort();
      throw AppFailure(
        tr('第 {0} 集的画面格式和其余集不同，无法无损合并。请分开选择格式相同的集，或删除后重新下载这些集。', [
          episodeRanges(others),
        ]),
      );
    }
    if (withAudio.isNotEmpty && withoutAudio.isNotEmpty) {
      final others = withAudio.length >= withoutAudio.length
          ? withoutAudio
          : withAudio;
      throw AppFailure(
        tr('第 {0} 集的音轨有无状态和其余集不同，无法无损合并。请分开选择格式相同的集，或删除后重新下载这些集。', [
          episodeRanges(others),
        ]),
      );
    }
    final audioCounts = _probes
        .map(
          (probe) => probe.streams
              .where((stream) => stream['codec_type'] == 'audio')
              .length,
        )
        .toSet();
    if (audioCounts.length > 1) {
      throw AppFailure(tr('所选分集的音轨数量不同，请分开合并以保留全部音轨'));
    }
    _subtitleIndexes = compatibleTextSubtitleIndexes(_probes.first);
    if (_probes.any(
      (probe) =>
          compatibleTextSubtitleIndexes(probe).join(',') !=
          _subtitleIndexes.join(','),
    )) {
      throw AppFailure(tr('所选分集的文本字幕轨布局不同，请分开合并以保留字幕'));
    }
    await repository.checkStorageSpace(_inputBytes);
    if (audioGroups.length > 1) {
      final target = _pickAudioTarget(
        _probes
            .expand(
              (probe) => probe.streams.where(
                (stream) => stream['codec_type'] == 'audio',
              ),
            )
            .toList(),
      );
      _audioSampleRate = target.sampleRate;
      _audioChannels = target.channels;
      for (var i = 0; i < audioStreams.length; i++) {
        final sameTarget = _probes[i].streams
            .where((stream) => stream['codec_type'] == 'audio')
            .every(
              (audio) =>
                  _isAacLc(audio) &&
                  _positiveInt(audio['sample_rate'], 0) == _audioSampleRate &&
                  _positiveInt(audio['channels'], 0) == _audioChannels,
            );
        if (!sameTarget) _audioNormalize.add(i);
      }
      if (_audioNormalize.isNotEmpty && _subtitleIndexes.isNotEmpty) {
        _audioNormalize
          ..clear()
          ..addAll(List.generate(_probes.length, (index) => index));
        _subtitleIndexes = List.generate(
          _subtitleIndexes.length,
          (index) => 1 + audioCounts.single + index,
        );
      }
    }
  }

  Future<void> write(String output, {String? file}) async {
    _check();
    final temporary = await Directory.systemTemp.createTemp('merge');
    try {
      await repository.checkStorageSpace(
        _inputBytes * (_audioNormalize.isNotEmpty ? 2 : 1),
        directory: temporary.path,
      );
      if (file != null) {
        await repository.checkStorageSpace(
          _inputBytes,
          directory: path.dirname(file),
        );
      }
      final files = List<String>.of(_files);
      if (_audioNormalize.isNotEmpty) {
        status = tr('统一音频');
        progress = 0;
        _notify();
        final totalDuration = _audioNormalize.fold<double>(
          0,
          (sum, index) => sum + (_durations[index] > 0 ? _durations[index] : 0),
        );
        var completedDuration = 0.0;
        for (var step = 0; step < _audioNormalize.length; step++) {
          _check();
          final index = _audioNormalize[step];
          final duration = _durations[index];
          final normalized = path.join(temporary.path, 'audio_$index.mp4');
          await executor.run(
            normalizeAudioArguments(
              files[index],
              normalized,
              sampleRate: _audioSampleRate,
              channels: _audioChannels,
              subtitleIndexes: compatibleTextSubtitleIndexes(_probes[index]),
            ),
            duration: duration,
            progress: (value) {
              if (totalDuration > 0 && duration > 0) {
                progress =
                    ((completedDuration + duration * value) / totalDuration)
                        .clamp(0, 1);
              } else {
                progress = ((step + value) / _audioNormalize.length).clamp(
                  0,
                  1,
                );
              }
              _notify();
            },
          );
          if (duration > 0) completedDuration += duration;
          files[index] = normalized;
          progress = totalDuration > 0
              ? (completedDuration / totalDuration).clamp(0, 1)
              : (step + 1) / _audioNormalize.length;
          _notify();
        }
      }
      _check();
      status = tr('合并视频');
      progress = 0;
      _notify();
      final list = File(path.join(temporary.path, 'concat.txt'));
      await list.writeAsString(
        'ffconcat version 1.0\n${files.map(_concatLine).join('\n')}\n',
        flush: true,
      );
      _check();
      await executor.run(
        arguments(
          list.path,
          output,
          faststart: file != null,
          subtitleIndexes: _subtitleIndexes,
        ),
        duration: _duration,
        progress: (value) {
          progress = value;
          _notify();
        },
      );
      if (file != null) {
        verifyMediaDuration(await executor.probe(file), _duration);
      }
    } catch (_) {
      if (file != null) {
        try {
          await File(file).delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      try {
        await temporary.delete(recursive: true);
      } catch (_) {}
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _notify();
    unawaited(executor.cancel());
  }

  void _check() {
    if (_cancelled) throw AppFailure(tr('已取消合并'));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
