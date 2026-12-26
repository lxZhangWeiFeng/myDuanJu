import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:duanju_app/local_seek_preview.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/seek_preview.dart';
import 'package:duanju_app/skip_learning.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fakes.dart';

class _CacheDirectory extends PathProviderPlatform {
  _CacheDirectory(this.directory);
  final Directory directory;

  @override
  Future<String?> getApplicationCachePath() async => directory.path;
}

class _LocalRepository extends FakeRepository {
  _LocalRepository(this.video);
  final File video;
  int releases = 0;

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      PlaybackPlan(url: video.path, local: true, session: 'local');

  @override
  Future<void> release(String session) async => releases++;
}

class _PreviewExecutor implements MediaExecutor {
  int runs = 0;
  bool corrupt = false;
  late File output;

  @override
  Future<MediaProbe> probe(String file) async => MediaProbe({
    'format': {'duration': '64'},
    'streams': [
      {'codec_type': 'video', 'codec_name': 'h264'},
    ],
  });

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    runs++;
    output = File(arguments.last);
    final jpeg = base64Decode(
      '/9j/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB'
      'AQEBAQEBAQEBAQEBAQEBAQH/wAALCABAAEABAREA/8QAJgABAAAAAAAAAAAAAAAAAAAAABAB'
      'AAAAAAAAAAAAAAAAAAAAAP/aAAgBAQAAPwAAAAAAAAAAAAAAAAAAAAAA/9k=',
    );
    await output.writeAsBytes(corrupt ? jpeg.sublist(0, 8) : jpeg);
  }

  @override
  Future<void> cancel() async {}
}

void main() {
  test('等分预览取正确行列，边界停在首尾帧', () {
    const grid = PreviewGrid(8, 8);
    expect(grid.frameAt(-1, 64000), 0);
    expect(grid.frameAt(7999, 64000), 7);
    expect(grid.frameAt(8000, 64000), 8);
    expect(grid.frameAt(32000, 64000), 32);
    expect(grid.frameAt(64000, 64000), 63);
    expect(grid.frameAt(65000, 64000), 63);
    expect(grid.frameAt(0, 0), isNull);
  });

  test('固定间隔预览拒绝没有覆盖的时间和异常网格', () async {
    const grid = PreviewGrid(4, 2, intervalMs: 2000);
    expect(grid.frameAt(15000, 22000), 7);
    expect(grid.frameAt(16000, 22000), isNull);
    expect(const PreviewGrid(0, 1).frameAt(2, 10), isNull);
    expect(const PreviewGrid(16, 16).frameAt(2, 10), isNull);
    expect(await SeekSheet.decode(Uint8List(4), grid), isNull);
    expect(await SeekSheet.decode(Uint8List(262145), grid), isNull);
    expect(PlaybackPlan.fromJson({'url': 'video'}).hasPreview, isFalse);
    expect(
      PlaybackPlan.fromJson({'url': 'video', 'hasPreview': true}).hasPreview,
      isTrue,
    );
  });

  test('本地预览使用单线程和单张输出', () {
    final args = LocalPreviewGenerator.arguments(
      '/file.mp4',
      '/file.part',
      64000,
    );
    expect(args[args.indexOf('-frames:v') + 1], '1');
    expect(args[args.indexOf('-threads') + 1], '1');
    expect(args[args.indexOf('-vf') + 1], contains('tile=8x8'));
    expect(args[args.indexOf('-vf') + 1], contains('fps=64000/64000'));
    expect(args.last, '/file.part');
  });

  test('本地预览只复用可解码的缓存，损坏后重新生成，失败时清理临时文件', () async {
    final directory = await Directory.systemTemp.createTemp('seek-preview-');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CacheDirectory(directory);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    final video = await File(
      '${directory.path}/video.mp4',
    ).writeAsString('video');
    final repository = _LocalRepository(video);
    final executor = _PreviewExecutor();
    final generator = LocalPreviewGenerator(
      repository,
      'a',
      executor: executor,
    );
    final job = downloadJob(drama('local'), 1);
    expect(await generator.generate(job), isTrue);
    expect(await generator.generate(job), isTrue);
    expect(executor.runs, 1);
    expect(await readLocalSeekPreview(video.path, 'b'), isNull);

    final cached = await executor.output.parent.list().single as File;
    await cached.writeAsBytes([255, 216, 255, 0]);
    expect(await generator.generate(job), isTrue);
    expect(executor.runs, 2);
    await cached.delete();
    executor.corrupt = true;
    expect(await generator.generate(job), isFalse);
    expect(await executor.output.exists(), isFalse);
    expect(await readLocalSeekPreview(video.path, 'a'), isNull);
    expect(repository.releases, 4);
  });

  test('忽略短视频、片中跳转、同一集重复和不相似的操作', () {
    final learning = SkipLearning();
    bool record(String episode, int from, int to, {int duration = 100}) =>
        learning.record(
          episode: episode,
          from: Duration(seconds: from),
          to: Duration(seconds: to),
          duration: Duration(seconds: duration),
          rule: const SkipRule(),
        );
    for (final episode in ['a', 'b']) {
      expect(record(episode, 0, 6, duration: 24), isFalse);
      expect(record(episode, 20, 30), isFalse);
      expect(record(episode, 1, 40), isFalse);
      expect(record(episode, 95, 70), isFalse);
    }
    expect(record('a', 1, 12), isFalse);
    expect(record('a', 1, 12), isFalse);
    expect(record('b', 1, 16), isFalse);
    expect(learning.suggestion.isEmpty, isTrue);
    expect(record('c', 2, 15), isTrue);
    expect(learning.suggestion.introSeconds, 15);
  });
}
