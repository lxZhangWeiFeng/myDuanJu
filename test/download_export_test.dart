import 'package:duanju_app/download_export.dart';
import 'package:flutter/services.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ExportRepository extends FakeRepository {
  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      PlaybackPlan(url: '/videos/${episode.number}.mp4', local: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('exports processed local mp4 through the device channel', () async {
    const channel = MethodChannel('duanju/device');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final repository = _ExportRepository();
    final show = drama('export', title: '短剧');
    await exportDownload(repository, downloadJob(show, 1), delete: false);
    expect(calls.single.method, 'exportVideo');
    expect(calls.single.arguments, containsPair('source', '/videos/1.mp4'));
    expect(calls.single.arguments, containsPair('name', '短剧 第01集.mp4'));
  });

  test('export names pad episode numbers to the episode count', () {
    expect(exportFileName('剧甲', 1, 0), '剧甲 第01集.mp4');
    expect(exportFileName('剧甲', 7, 80), '剧甲 第07集.mp4');
    expect(exportFileName('剧甲', 7, 120), '剧甲 第007集.mp4');
    expect(exportFileName('剧/甲', 105, 90), '剧_甲 第105集.mp4');
  });
}
