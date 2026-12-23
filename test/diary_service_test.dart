import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/diary_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Python 发现耗时只显示固定字段，刷新完成时通知日记', () async {
    final directory = await Directory.systemTemp.createTemp('discovery');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/app.log');
    DiaryService.nativeLogPath = file.path;
    addTearDown(() async {
      await DiaryService.clear();
      DiaryService.nativeLogPath = null;
    });
    const timing =
        'total=3321ms queue=42ms compile=0ms startup=1000ms network=2200ms requests=3';
    final time = DateTime(2026, 10, 22, 9, 5, 7, 300);
    await file.writeAsString(
      [
        for (final message in [timing, '$timing token=secret', 'invalid'])
          jsonEncode({
            'time': time.toUtc().toIso8601String(),
            'event': 'python_discovery_slow',
            'source': 'private-source',
            'host': 'private-host',
            'message': message,
          }),
      ].join('\n'),
    );
    final revision = DiaryService.revision.value;
    await DiaryService.refreshNativeLogs();
    expect(DiaryService.entries, [
      '[09:05:07.3] [Python] python_discovery_slow $timing',
    ]);
    expect(DiaryService.revision.value, revision + 1);
    await DiaryService.refreshNativeLogs();
    expect(DiaryService.revision.value, revision + 1);
  });

  test('Python 导入耗时只显示白名单阶段和毫秒数', () async {
    final directory = await Directory.systemTemp.createTemp('python-import');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/app.log');
    DiaryService.nativeLogPath = file.path;
    addTearDown(() async {
      await DiaryService.clear();
      DiaryService.nativeLogPath = null;
    });
    const local =
        'total=2100ms read=10ms verify=15ms static=2ms cachedOrJoined=2ms '
        'queue=10ms compile=1000ms startAndInspect=1000ms '
        'pack=5ms inventory=30ms stage=26ms';
    const remote = 'total=1400ms download=1300ms inspect=100ms';
    final time = DateTime(2026, 10, 22, 9, 5, 7, 300);
    await file.writeAsString(
      [
        for (final message in [
          local,
          remote,
          '$local file=private.py',
          '$remote url=https://example.test/source.py',
          'total=1300ms read=/private/source.py',
          'total=1300ms upload=10ms',
          'total=1300ms read=2s',
          'total=1300ms queue=-1ms',
          'total=1300ms',
          '$remote\n',
          1400,
        ])
          jsonEncode({
            'time': time.toUtc().toIso8601String(),
            'event': 'python_import_slow',
            'source': 'private-source',
            'host': 'private-host',
            'message': message,
          }),
      ].join('\n'),
    );
    await DiaryService.refreshNativeLogs();
    expect(DiaryService.entries, [
      '[09:05:07.3] [Python] python_import_slow $local',
      '[09:05:07.3] [Python] python_import_slow $remote',
    ]);
  });

  test('native stream events are shown as readable lines', () async {
    final directory = await Directory.systemTemp.createTemp('diary');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/app.log';
    final time = DateTime(2026, 10, 22, 9, 5, 7, 300);
    await File(path).writeAsString(
      [
        {
          'time': time.toUtc().toIso8601String(),
          'level': 'warning',
          'event': 'stream.upstream_status',
          'host': 'cdn.test',
          'httpStatus': 403,
          'message': 'session=abc asset=segment path=/a.ts',
        },
        {
          'time': time.toUtc().toIso8601String(),
          'level': 'error',
          'event': 'cover_failed',
          'message': 'ignored',
        },
      ].map(jsonEncode).join('\n'),
    );
    DiaryService.nativeLogPath = path;
    addTearDown(() => DiaryService.nativeLogPath = null);

    await DiaryService.refreshNativeLogs();

    expect(DiaryService.entries, [
      '[09:05:07.3] [Stream] upstream_status cdn.test HTTP 403 '
          'session=abc asset=segment path=/a.ts',
    ]);

    await DiaryService.clear();
    await DiaryService.refreshNativeLogs();

    expect(DiaryService.entries, isEmpty);
    expect(File(path).existsSync(), isFalse);
  });
}
