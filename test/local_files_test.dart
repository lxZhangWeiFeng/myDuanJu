import 'dart:io';

import 'package:duanju_app/local_files.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _FailingBatchFiles extends LocalFiles {
  _FailingBatchFiles(super.root);

  String? failingName;
  bool failAfterWrite = false;
  int writes = 0;

  @override
  Future<void> persist(File file, String content, {bool flush = true}) async {
    writes++;
    if (failingName != null && file.path.contains('$failingName.')) {
      if (failAfterWrite) await super.persist(file, content, flush: flush);
      throw const FileSystemException('Staging write failed');
    }
    await super.persist(file, content, flush: flush);
  }
}

void main() {
  test('empty atomic batch does not create a store', () async {
    final files = _FailingBatchFiles(temporaryFiles().root);
    await files.writeBatch({});
    expect(files.writes, 0);
    expect(await files.root.exists(), isFalse);
    expect(await Directory('${files.root.path}.new').exists(), isFalse);
    expect(await Directory('${files.root.path}.old').exists(), isFalse);
  });

  test('empty atomic batch leaves an existing store untouched', () async {
    final files = _FailingBatchFiles(temporaryFiles().root);
    await files.replaceAll({
      LocalFiles.marker: {'active': 'default'},
      'settings.json': {'value': 1},
    });
    final before = await files.dump();
    files.writes = 0;
    await files.writeBatch({});
    expect(files.writes, 0);
    expect(await files.dump(), before);
    expect(await Directory('${files.root.path}.new').exists(), isFalse);
    expect(await Directory('${files.root.path}.old').exists(), isFalse);
  });

  for (final existing in [false, true]) {
    for (final afterWrite in [false, true]) {
      test(
        'batch staging failure cleans up: existing=$existing, afterWrite=$afterWrite',
        () async {
          final files = _FailingBatchFiles(temporaryFiles().root);
          if (existing) {
            await files.replaceAll({
              LocalFiles.marker: {'active': 'default'},
              'settings.json': {'value': 1},
            });
          }
          final before = await files.dump();
          files.failingName = 'late.json';
          files.failAfterWrite = afterWrite;
          final changes = {
            LocalFiles.marker: {'active': 'next'},
            'settings.json': {'value': 2},
            'late.json': {'value': 3},
          };
          await expectLater(
            files.writeBatch(changes),
            throwsA(isA<FileSystemException>()),
          );
          expect(await files.root.exists(), existing);
          expect(await Directory('${files.root.path}.new').exists(), isFalse);
          expect(await Directory('${files.root.path}.old').exists(), isFalse);
          final reopened = LocalFiles(files.root);
          expect(await reopened.exists(), existing);
          expect(await reopened.dump(), before);
          files.failingName = null;
          await files.writeBatch(changes);
          expect(await reopened.exists(), isTrue);
          expect(await reopened.read(LocalFiles.marker), {'active': 'next'});
          expect(await reopened.read('settings.json'), {'value': 2});
          expect(await reopened.read('late.json'), {'value': 3});
        },
      );
    }
  }

  test('atomic batch creates an absent local-file root', () async {
    final files = temporaryFiles();
    expect(await files.root.exists(), isFalse);
    await files.writeBatch({
      LocalFiles.marker: {'active': 'default', 'profiles': []},
      'users/default/favorites.json': {'favorites': [], 'followStates': {}},
    });
    expect(await files.exists(), isTrue);
    expect(await files.read('users/default/favorites.json'), {
      'favorites': [],
      'followStates': {},
    });
    await files.writeBatch({
      'settings.json': {'themeMode': 'dark'},
    });
    expect(await files.read(LocalFiles.marker), {
      'active': 'default',
      'profiles': [],
    });
    expect(await files.read('settings.json'), {'themeMode': 'dark'});
  });

  test(
    'dump awaits root existence and handles absent and populated stores',
    () async {
      final files = temporaryFiles();
      expect(await files.dump(), isEmpty);
      await files.write('settings.json', {'value': 1});
      expect(await files.dump(), {'settings.json': '{"value":1}'});
    },
  );
}
