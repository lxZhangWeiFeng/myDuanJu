import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  tearDown(() => applyLanguage('zh'));

  const report = {
    'runtimeVersion': '3.15.2',
    'inventoryReady': true,
    'dynamic': true,
    'imports': [
      {'name': 'base.spider', 'status': 'bridge'},
      {'name': 'lxml', 'status': 'missing'},
      {'name': 'late', 'status': 'missing', 'conditional': true},
      {'name': 'future', 'status': 'unrecognized'},
    ],
  };

  test('preflight keeps top-level and conditional imports distinct', () {
    final module = SourceModule.fromJson({
      'id': 'demo',
      'name': 'Demo',
      'runtime': 'python',
      'pythonCompatibility': report,
    });
    final compatibility = module.pythonCompatibility!;
    expect(compatibility.inventoryReady, isTrue);
    expect(compatibility.hasDynamicImports, isTrue);
    expect(compatibility.unavailable(conditional: false), ['lxml']);
    expect(compatibility.unavailable(conditional: true), ['late']);
    expect(compatibility.imports.first.status, PythonImportStatus.bridge);
    expect(compatibility.imports.last.status, PythonImportStatus.unchecked);
    expect(SourceModule.fromJson({'id': 'legacy'}).pythonCompatibility, isNull);
  });

  test('runtime diagnostics retain the named dependency and the raw error', () {
    applyLanguage('en');
    final failure = AppFailure.fromNative({
      'code': 'python_dependency_missing',
      'error': "Python source: ModuleNotFoundError: No module named 'lxml'",
      'pythonDependency': 'lxml',
    });
    expect(failure.code, 'python_dependency_missing');
    expect(failure.pythonDiagnostic?.dependency, 'lxml');
    expect(
      failure.message,
      contains('PY Sandbox is missing the module "lxml"'),
    );
    expect(failure.message, contains('ModuleNotFoundError'));
    final missingRuntime = AppFailure.fromNative({
      'code': 'python_runtime_missing',
      'error': 'Runtime not installed',
    });
    expect(missingRuntime.message, contains('Modules → Manual → PY Sandbox'));
  });

  test('native bridge parses batched static and observed issues', () async {
    final repository = NativeRepository(
      request: (raw) async {
        final request = jsonDecode(raw) as Map<String, dynamic>;
        expect(request['action'], 'checkPythonCompatibility');
        return {
          'ok': true,
          'data': {
            'items': [
              {
                'id': 'demo',
                'name': 'Demo',
                'compatibility': report,
                'lastIssue': {
                  'code': 'python_dependency_missing',
                  'dependency': 'dynamic_plugin',
                },
              },
              {'id': 'older', 'name': 'Older', 'error': 'Invalid source'},
            ],
          },
        };
      },
    );
    final results = await repository.checkPythonCompatibility();
    expect(results.map((item) => item.id), ['demo', 'older']);
    expect(results.first.hasIssue, isTrue);
    expect(results.first.lastIssue?.dependency, 'dynamic_plugin');
    expect(results.last.error, 'Invalid source');
  });

  test('batch results cannot cross a profile switch', () async {
    final store = await openStore();
    await store.saveProfile(name: 'Visitor', sources: [], download: false);
    final visitor = store.profiles.firstWhere((profile) => !profile.admin);
    final response = Completer<Map<String, dynamic>>();
    var requests = 0;
    final repository = NativeRepository(
      request: (_) {
        requests++;
        return response.future;
      },
    )..access = store;
    final pending = expectLater(
      repository.checkPythonCompatibility(),
      throwsA(
        isA<AppFailure>().having(
          (failure) => failure.message,
          'message',
          tr('用户已切换，请重新操作'),
        ),
      ),
    );
    await store.switchProfile(visitor.id);
    response.complete({
      'ok': true,
      'data': {'items': []},
    });
    await pending;
    await expectLater(
      repository.checkPythonCompatibility(),
      throwsA(isA<AppFailure>()),
    );
    expect(requests, 1);
  });

  test('a locked administrator cannot start a scan', () async {
    final store = await openStore();
    await store.saveProfile(
      id: 'default',
      name: 'Admin',
      sources: [],
      download: true,
      pin: 'test-password',
    );
    store.lock();
    expect(store.locked, isTrue);
    final repository = NativeRepository(
      request: (_) async => fail('Locked scan reached native core'),
    )..access = store;
    await expectLater(
      repository.checkPythonCompatibility(),
      throwsA(isA<AppFailure>()),
    );
  });
}
