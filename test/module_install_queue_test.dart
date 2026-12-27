import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/module_install_queue.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _QueueRepository extends FakeRepository {
  final pending = <String, Completer<SourceModule>>{};
  final discarded = <String>[];

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    String repositoryId = '',
    String repositoryUrl = '',
    String version = '',
    bool bundled = false,
  }) {
    final request = Completer<SourceModule>();
    pending[indexed] = request;
    return request.future;
  }

  void complete(String id) =>
      pending[id]!.complete(SourceModule(id: id, name: id, token: id));

  @override
  Future<void> discardModulePackages(List<String> tokens) async =>
      discarded.addAll(tokens);
}

void main() {
  final entries = [
    for (final id in ['first', 'second', 'third'])
      ModuleIndexEntry(id: id, name: id, version: '1.0.0'),
  ];
  test('本地多选保留顺序和异常，冲突项均不可安装，原始令牌仍可回收', () {
    const first = SourceModule(id: 'same', name: 'A', token: 'a');
    const second = SourceModule(id: 'second', name: 'B', token: 'b');
    const duplicate = SourceModule(id: 'same', name: 'C', token: 'c');
    const items = [
      ModuleBundleItem('a.zip', first, ''),
      ModuleBundleItem('b.zip', second, ''),
      ModuleBundleItem('broken.zip', null, 'invalid'),
      ModuleBundleItem('c.zip', duplicate, ''),
    ];
    final preview = moduleImportPreview(items);
    expect(preview.map((item) => item.path), items.map((item) => item.path));
    expect(preview.map((item) => item.module), [null, second, null, null]);
    expect(preview.first.error, contains('same'));
    expect(preview.last.error, preview.first.error);
    expect(preview[2].error, 'invalid');
    expect(items.map((item) => item.module?.token), ['a', 'b', null, 'c']);
  });

  test('包内重复的标识仍参与跨 ZIP 判重', () {
    final items = [
      for (final path in ['a.zip/first', 'a.zip/second'])
        ModuleBundleItem.fromJson({'path': path, 'id': 'abc', 'error': '包内重复'}),
      const ModuleBundleItem(
        'b.zip',
        SourceModule(id: 'abc', name: 'B', token: 'token-b'),
        '',
      ),
    ];
    final preview = moduleImportPreview(items);
    expect(preview.every((item) => item.module == null), isTrue);
    expect(preview.first.error, '包内重复');
    expect(preview.last.error, contains('abc'));
    expect(items.last.module?.token, 'token-b');
  });

  test('用户切换后丢弃迟到的多源 ZIP 中每个有效暂存包', () async {
    final store = await openStore();
    await store.saveProfile(name: 'Visitor', sources: [], download: false);
    final visitor = store.profiles.firstWhere((profile) => !profile.admin);
    final response = Completer<Map<String, dynamic>>();
    final calls = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        calls.add(input);
        if (input['action'] == 'discardModulePackages') return {'ok': true};
        return response.future;
      },
    )..access = store;
    final pending = expectLater(
      repository.prepareModuleBundle('bundle.zip'),
      throwsA(isA<AppFailure>()),
    );
    await store.switchProfile(visitor.id);
    response.complete({
      'ok': true,
      'data': {
        'items': [
          {
            'module': {'token': 'a'},
          },
          {'error': 'invalid'},
          {
            'module': {'token': 'b'},
          },
        ],
      },
    });
    await pending;
    expect(calls.last, {
      'action': 'discardModulePackages',
      'tokens': ['a', 'b'],
    });
    expect(calls, hasLength(2));
  });

  test('从备份安装站源时只使用已校验的本地包，缺失时不会联网替换', () async {
    final repository = _QueueRepository();
    final tokens = <String>[];
    final failed = <String>[];
    await runModuleInstallQueue(
      repository,
      entries,
      prepared: const {
        'first': SourceModule(id: 'first', name: '本地', token: 'zip-token'),
        'second': SourceModule(id: 'other', name: '不匹配', token: 'wrong'),
      },
      canContinue: () => true,
      install: (entry, module) async {
        tokens.add(module.token);
        return true;
      },
      onFailure: (entry, failure) => failed.add(entry.id),
    );
    expect(repository.pending, isEmpty);
    expect(tokens, ['zip-token']);
    expect(failed, ['second', 'third']);
  });

  test(
    'two preparations, ordered serial installs and independent failures',
    () async {
      final repository = _QueueRepository();
      final calls = <String>[];
      final firstInstall = Completer<void>();
      final queue = runModuleInstallQueue(
        repository,
        entries,
        canContinue: () => true,
        install: (entry, module) async {
          calls.add(module.id);
          if (module.id == 'first') await firstInstall.future;
          return module.id != 'third';
        },
        onFailure: (entry, error) => calls.add('error:${entry.id}'),
      );
      expect(repository.pending.keys, ['first', 'second']);
      repository.pending['second']!.completeError(StateError('failed'));
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      repository.complete('first');
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['first']);
      firstInstall.complete();
      await Future<void>.delayed(Duration.zero);
      repository.complete('third');
      await queue;
      expect(calls, ['first', 'error:second', 'third']);
      expect(repository.discarded, ['third']);
    },
  );

  test('low power serializes preparation and cleans failed installs', () async {
    final repository = _QueueRepository();
    final failures = <String>[];
    final queue = runModuleInstallQueue(
      repository,
      entries.take(2).toList(),
      serial: true,
      canContinue: () => true,
      install: (entry, _) async {
        if (entry.id == 'first') throw StateError('failed');
        return true;
      },
      onFailure: (entry, _) => failures.add(entry.id),
    );
    expect(repository.pending.keys, ['first']);
    repository.complete('first');
    await Future<void>.delayed(Duration.zero);
    repository.complete('second');
    await queue;
    expect(failures, ['first']);
    expect(repository.discarded, ['first']);
  });

  test('中止后立即回收已就绪的包并延迟回收仍在准备的包', () async {
    final repository = _QueueRepository();
    var allowed = true;
    final queue = runModuleInstallQueue(
      repository,
      entries,
      canContinue: () => allowed,
      install: (_, _) async => fail('install after cancellation'),
      onFailure: (_, _) => fail('unexpected error'),
    );
    allowed = false;
    repository.complete('first');
    await queue.timeout(const Duration(seconds: 1));
    expect(repository.discarded, ['first']);
    expect(repository.pending, hasLength(2));
    expect(repository.pending['second']!.isCompleted, isFalse);

    repository.complete('second');
    await Future<void>.delayed(Duration.zero);
    expect(repository.discarded, ['first', 'second']);
  });

  test('a late preparation is discarded when the profile changes', () async {
    final store = await openStore();
    await store.saveProfile(name: 'Visitor', sources: [], download: false);
    final visitor = store.profiles.firstWhere((profile) => !profile.admin);
    final response = Completer<Map<String, dynamic>>();
    final calls = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        calls.add(input);
        if (input['action'] == 'discardModulePackages') return {'ok': true};
        return response.future;
      },
    )..access = store;
    final epoch = store.profileEpoch;
    final pending = expectLater(
      repository.prepareModule(file: 'name.zip'),
      throwsA(isA<AppFailure>()),
    );
    await store.switchProfile(visitor.id);
    response.complete({
      'ok': true,
      'data': {'token': 'staged'},
    });
    await pending;
    expect(calls.first['profileEpoch'], epoch);
    expect(calls.last, {
      'action': 'discardModulePackages',
      'tokens': ['staged'],
    });
    await expectLater(
      repository.prepareModule(indexed: 'other'),
      throwsA(isA<AppFailure>()),
    );
    expect(calls, hasLength(2));
  });
}
