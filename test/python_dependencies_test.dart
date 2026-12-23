import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  const package = {
    'id': 'example-tools',
    'name': 'Example-Tools',
    'version': '2.1',
    'sha256': 'checked-digest',
    'imports': ['example_tools'],
    'requires': ['other-tools>=1.0'],
    'requiresCount': 1,
  };

  test(
    'previews an exact release and installs only the confirmed hash',
    () async {
      final requests = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (raw) async {
          final request = jsonDecode(raw) as Map<String, dynamic>;
          expect(request['action'], 'pythonDependencies');
          requests.add(request);
          return {
            'ok': true,
            'data': switch (request['command']) {
              'prepare' => {
                ...package,
                'token': 'staged-wheel',
                'filename': 'example_tools-2.1-py3-none-any.whl',
                'origin': 'pypi',
                'previous': '1.2',
              },
              'list' => {
                'items': [package],
              },
              _ => package,
            },
          };
        },
      );
      final preview = await repository.preparePythonDependency(
        name: 'Example-Tools',
        version: '2.1',
      );
      expect(requests, hasLength(1));
      expect(requests.single['package'], 'Example-Tools');
      expect(requests.single['version'], '2.1');
      expect(preview.fromPyPI, isTrue);
      expect(preview.previous, '1.2');
      expect(preview.dependency.requires, ['other-tools>=1.0']);
      await repository.installPythonDependency(preview);
      expect(requests.last['token'], 'staged-wheel');
      expect(requests.last['sha256'], 'checked-digest');
      expect((await repository.pythonDependencies()).single.imports, [
        'example_tools',
      ]);
      await repository.removePythonDependency('example-tools');
      expect(requests.last['package'], 'example-tools');
      expect(requests.map((request) => request['command']), [
        'prepare',
        'install',
        'list',
        'remove',
      ]);
    },
  );

  test('local files and publisher hashes are passed to preflight', () async {
    final repository = NativeRepository(
      request: (raw) async {
        final request = jsonDecode(raw) as Map<String, dynamic>;
        expect(request['command'], 'prepare');
        expect(request['file'], '/selected/example_tools-2.1-py3-none-any.whl');
        expect(request['filename'], 'example_tools-2.1-py3-none-any.whl');
        expect(request['sha256'], 'a' * 64);
        return {
          'ok': true,
          'data': {...package, 'origin': 'local'},
        };
      },
    );
    final preview = await repository.preparePythonDependency(
      file: '/selected/example_tools-2.1-py3-none-any.whl',
      filename: 'example_tools-2.1-py3-none-any.whl',
      sha256: 'a' * 64,
    );
    expect(preview.fromPyPI, isFalse);
  });

  test('shared imports are available without being treated as built-ins', () {
    final report = PythonCompatibility.fromJson({
      'runtimeVersion': '3.15.2',
      'inventoryReady': true,
      'imports': [
        {'name': 'example_tools', 'status': 'shared'},
      ],
    });
    expect(report.imports.single.status, PythonImportStatus.shared);
    expect(report.hasUnavailable, isFalse);
  });

  test(
    'a non-administrator cannot prepare, install or remove a wheel',
    () async {
      final store = await openStore();
      await store.saveProfile(name: 'Viewer', sources: [], download: false);
      await store.switchProfile(
        store.profiles.firstWhere((user) => !user.admin).id,
      );
      final repository = NativeRepository(
        request: (_) async => fail('Dependency change reached native core'),
      )..access = store;
      const preview = PythonDependencyPreview(
        dependency: PythonDependencyInfo(
          id: 'example-tools',
          name: 'Example-Tools',
        ),
        token: 'staged-wheel',
      );
      await expectLater(
        repository.preparePythonDependency(
          name: 'example-tools',
          version: '2.1',
        ),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        repository.installPythonDependency(preview),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        repository.removePythonDependency('example-tools'),
        throwsA(isA<AppFailure>()),
      );
    },
  );
}
