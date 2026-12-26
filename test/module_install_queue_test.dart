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
      ensurePython: () async => fail('不需要 Python 环境'),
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
        ensurePython: () async => fail('unexpected runtime'),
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
      ensurePython: () async => fail('unexpected runtime'),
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
      ensurePython: () async => fail('unexpected runtime'),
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

  test(
    'one runtime confirmation, no Python preparation after refusal',
    () async {
      final repository = _QueueRepository();
      var prompts = 0, failed = 0;
      await runModuleInstallQueue(
        repository,
        [
          for (final entry in entries)
            ModuleIndexEntry(
              id: entry.id,
              name: entry.name,
              version: entry.version,
              runtime: 'python',
            ),
        ],
        canContinue: () => true,
        ensurePython: () async {
          prompts++;
          return false;
        },
        install: (_, _) async => fail('unexpected installation'),
        onFailure: (_, _) => failed++,
      );
      expect(prompts, 1);
      expect(failed, 3);
      expect(repository.pending, isEmpty);
    },
  );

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
      repository.preparePythonModule('file', 'name.py'),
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
