import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/module_updates.dart';
import 'package:duanju_app/source_account.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/modules/module_install.dart';
import 'package:duanju_app/ui/modules/module_repository_dialog.dart';
import 'package:duanju_app/ui/modules/modules_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const custom = ModuleRepository(
  id: 'my_repo',
  name: '自定义',
  url: 'https://example.com/index.json',
  autoUpdate: false,
  priority: 8,
  note: '备注',
  moduleCount: 2,
  lastError: 'temporary',
);

class FailingBackupFiles extends LocalFiles {
  FailingBackupFiles(super.root);
  bool fail = false;

  @override
  Future<void> replaceAll(Map<String, Object?> files) {
    if (fail) throw StateError('backup write');
    return super.replaceAll(files);
  }
}

class _InstallRepository extends FakeRepository {
  final prepared = <(String, String, String)>[];
  final installed = <String>[];
  final restoreIds = <String?>[];
  final initialized = <String>[];
  final discarded = <String>[];
  final refreshes = <bool>[];
  ModuleStore index = const ModuleStore([], repositories: [custom]);
  Completer<void>? preparing;
  Completer<bool>? checkingDevice;
  bool failDiscard = false;

  @override
  Future<ModuleStore> moduleIndex({
    bool force = false,
    bool updatesOnly = false,
    String repositoryId = '',
  }) async {
    refreshes.add(force);
    return index;
  }

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    String repositoryId = '',
    String repositoryUrl = '',
    String version = '',
    bool bundled = false,
  }) async {
    prepared.add((indexed, repositoryUrl, version));
    if (preparing case final gate?) await gate.future;
    return SourceModule(
      id: indexed,
      name: indexed,
      token: indexed,
      adult: indexed == 'restricted',
    );
  }

  @override
  Future<String> installModule(String token, {String? restoreId}) async {
    installed.add(token);
    restoreIds.add(restoreId);
    return restoreId ?? token;
  }

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async {
    initialized.add(register ? 'register' : 'devices');
    if (!register && checkingDevice != null) return checkingDevice!.future;
    return register;
  }

  @override
  Future<SourceAccount> sourceAccount(String source) async {
    initialized.add('account');
    return const SourceAccount(guest: true);
  }

  @override
  Future<SourceAccount> ensureGuestSourceAccount(String source) async {
    initialized.add('guest');
    return const SourceAccount(loggedIn: true);
  }

  @override
  Future<void> discardModulePackages(List<String> tokens) async {
    discarded.addAll(tokens);
    if (failDiscard) throw StateError('已锁定');
  }
}

ModuleIndexEntry _entry(String id) => ModuleIndexEntry(
  id: id,
  name: id,
  version: '2.0.0',
  repositoryId: custom.id,
  repositoryUrl: custom.url,
);

Future<BuildContext> _installContext(
  WidgetTester tester,
  AppRepository repository,
) async {
  await tester.pumpWidget(
    AppScope(
      repository: repository,
      child: const MaterialApp(home: Scaffold(body: SizedBox())),
    ),
  );
  return tester.element(find.byType(Scaffold));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('已停用的订阅源不再参与筛选，退出模块页仍回收单装暂存包', (tester) async {
    final store = await openStore();
    const old = ModuleRepository(
      id: 'old',
      name: '原订阅源',
      url: 'https://example.com/old.json',
    );
    final repository = _InstallRepository()
      ..index = ModuleStore([], repositories: [old, custom.withEnabled(false)]);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(home: ModulesPage(store: store)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('在线仓库'));
    await tester.pumpAndSettle();
    expect(find.text(custom.name), findsNothing);
    await tester.tap(find.text(old.name));
    await tester.pumpAndSettle();
    repository.index = ModuleStore(
      [_entry('one')],
      repositories: [old.withEnabled(false), custom.withEnabled(true)],
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text(old.name), findsNothing);
    expect(find.text(custom.name), findsOneWidget);

    final preparing = repository.preparing = Completer<void>();
    await tester.tap(find.text('安装'));
    await tester.pump();
    expect(repository.prepared, [('one', custom.url, '2.0.0')]);
    await tester.pumpWidget(const SizedBox.shrink());
    preparing.complete();
    await tester.pump();
    expect(repository.discarded, ['one']);
    expect(repository.installed, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('订阅源编辑器使用支持负数的优先级键盘', (tester) async {
    final repository = _InstallRepository();
    final context = await _installContext(tester, repository);
    final dialog = showModuleRepositoryManager(context, repository, const []);
    await tester.pumpAndSettle();
    await tester.tap(find.text('新增订阅源'));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(
      fields.map((field) => field.keyboardType),
      contains(const TextInputType.numberWithOptions(signed: true)),
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(await dialog, isFalse);
  });

  testWidgets('批量安装拒绝分级不符的模块，继续安装其余条目', (tester) async {
    final store = await openStore();
    final repository = _InstallRepository();
    final context = await _installContext(tester, repository);
    final result = await installIndexedModules(context, repository, store, [
      _entry('restricted'),
      _entry('other'),
    ], enable: false);
    expect(result.succeeded, 1);
    expect(result.failed, 1);
    expect(result.message, contains('单独确认安装'));
    expect(repository.prepared, [
      ('restricted', custom.url, '2.0.0'),
      ('other', custom.url, '2.0.0'),
    ]);
    expect(repository.installed, ['other']);
    expect(repository.restoreIds, [null]);
    expect(repository.discarded, ['restricted']);
  });

  testWidgets('批量安装中断后仍清理已暂存的模块，忽略清理失败', (tester) async {
    final store = await openStore();
    final repository = _InstallRepository()..failDiscard = true;
    final context = await _installContext(tester, repository);
    await installIndexedModules(context, repository, store, [
      _entry('first'),
      _entry('other'),
    ], canContinue: () => repository.prepared.isEmpty);
    expect(repository.installed, isEmpty);
    expect(repository.discarded, ['first']);
    expect(repository.prepared, hasLength(1));
  });

  test('恢复停用站源跳过初始化，重新启用后才注册，检查中再次停用时中止', () async {
    final previous = SourceSite.allValues;
    addTearDown(() => SourceSite.install(previous));
    SourceSite.install(const [
      SourceSite('one', '站源', '', devices: true, account: true),
    ]);
    final store = await openStore();
    final repository = _InstallRepository();
    const module = SourceModule(id: 'one', name: '站源', token: 'local');
    await store.setSourceEnabled('one', false);
    await applyModuleInstall(repository, store, module, restoring: true);
    expect(repository.installed, ['local']);
    expect(store.sourceEnabled('one'), isFalse);
    expect(repository.initialized, isEmpty);
    await store.setSourceEnabled('one', true);
    final check = repository.checkingDevice = Completer<bool>();
    final initializing = initializeEnabledModule(repository, store, 'one');
    await store.setSourceEnabled('one', false);
    check.complete(false);
    await initializing;
    expect(repository.initialized, ['devices']);
    repository.initialized.clear();
    await store.setSourceEnabled('one', true);
    await initializeEnabledModule(repository, store, 'one');
    expect(repository.installed, ['local']);
    expect(repository.initialized, ['devices', 'register', 'account', 'guest']);
  });

  testWidgets('ZIP 补装与旧 JSON 恢复都按站源 ID 防止覆盖，补装保留原待装列表', (tester) async {
    final store = await openStore();
    await store.importBackup(await store.exportBackup(modules: ['one']));
    final repository = _InstallRepository()
      ..index = ModuleStore([_entry('one')]);
    final context = await _installContext(tester, repository);
    final BackupPackages packages = (
      modules: const {'two': SourceModule(id: 'two', name: '本地', token: 'zip')},
      discard: () async {},
    );
    final selected = offerRestoredModules(
      context,
      store,
      selected: (ids: ['two'], packages: packages),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部安装'));
    await tester.pumpAndSettle();
    await selected;
    expect(store.restoredModules, ['one']);
    expect(repository.prepared, isEmpty);
    expect(repository.refreshes, isEmpty);
    expect(repository.installed, ['zip']);
    expect(repository.restoreIds, ['two']);

    final restore = offerRestoredModules(context, store);
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部安装'));
    await tester.pumpAndSettle();
    await restore;
    expect(store.restoredModules, isEmpty);
    expect(repository.installed, ['zip', 'one']);
    expect(repository.restoreIds, ['two', 'one']);
  });

  testWidgets('恢复遇到同步失败时保留列表，重试后区分部分失败与模块不存在', (tester) async {
    final store = await openStore();
    await store.importBackup(await store.exportBackup(modules: ['one', 'two']));
    final repository = _InstallRepository();
    final context = await _installContext(tester, repository);
    await offerRestoredModules(context, store);
    await tester.pumpAndSettle();
    expect(store.restoredModules, ['one', 'two']);
    expect(find.textContaining('已保留 2 个待安装模块'), findsOneWidget);

    repository.index = ModuleStore([_entry('one')], repositories: [custom]);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(repository.refreshes, [false, true]);
    expect(find.textContaining('部分订阅源同步失败'), findsOneWidget);
    expect(find.textContaining('不在仓库里'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.restoredModules, ['two']);
  });

  testWidgets('批量确认只构建可见范围附近的模块', (tester) async {
    final entries = List.generate(2000, (index) => _entry('demo$index'));
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        child: MaterialApp(
          home: BatchInstallDialog(
            entries: entries,
            title: '安装',
            message: '确认',
          ),
        ),
      ),
    );
    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('demo0 · 2.0.0'), findsOneWidget);
    expect(find.text('demo1999 · 2.0.0', skipOffstage: false), findsNothing);
    expect(find.byType(SelectableText), findsNothing);
  });

  test('repository URLs normalize pasted GitHub repository and raw links', () {
    expect(
      normalizeModuleRepositoryUrl(' https://github.com/org/sources.git/ '),
      'https://raw.githubusercontent.com/org/sources/HEAD/index.json',
    );
    expect(
      normalizeModuleRepositoryUrl(
        'https://github.com/org/sources/blob/main/dir/index.json#L1',
      ),
      'https://raw.githubusercontent.com/org/sources/main/dir/index.json',
    );
    expect(
      normalizeModuleRepositoryUrl(
        'https://github.com/org/sources/blob/feature%2Fbranch/index.json',
      ),
      'https://raw.githubusercontent.com/org/sources/feature%2Fbranch/index.json',
    );
    expect(
      normalizeModuleRepositoryUrl('http://EXAMPLE.com:80/api?key=1#x'),
      'http://example.com/api?key=1',
    );
    for (final url in [
      'https://',
      'file:///local',
      'https://user@example.com/index.json',
      'https://@example.com/index.json',
      'https://github.com:/o/r',
      'https://example.com:0/index.json',
      'https://example.com:65536/index.json',
      'https://github.com/o/r/issues',
      'https://x/a b',
    ]) {
      expect(normalizeModuleRepositoryUrl(url), isNull, reason: url);
    }
  });

  test('repository URLs normalize host and default HTTP and HTTPS ports', () {
    final urls = {
      'https://GITHUB.COM:443/owner/repo':
          'https://raw.githubusercontent.com/owner/repo/HEAD/index.json',
      'http://WWW.GITHUB.COM:80/owner/repo/raw/main/index.json':
          'https://raw.githubusercontent.com/owner/repo/main/index.json',
      'HTTPS://EXAMPLE.COM:443/index.json?build=2#top':
          'https://example.com/index.json?build=2',
      'http://EXAMPLE.COM:0080/index.json': 'http://example.com/index.json',
      'https://GITHUB.COM:08443/owner/repo':
          'https://github.com:8443/owner/repo',
      'https://[2001:DB8::A]:443/index.json':
          'https://[2001:db8::a]/index.json',
    };
    for (final entry in urls.entries) {
      expect(normalizeModuleRepositoryUrl(entry.key), entry.value);
    }
  });

  test('module index preserves source origin, health and update priority', () {
    final store = ModuleStore.fromJson({
      'items': [
        {
          'id': 'sample',
          'name': 'Sample',
          'version': '2.0.0',
          'runtime': 'js',
          'repositoryId': 'manual',
          'repositoryName': '我的订阅源',
        },
      ],
      'alternatives': [
        for (final (id, version, priority) in [
          ('community', '1.2.0', 0),
          ('custom', '1.2.0', 9),
          ('low', '1.1.0', 50),
        ])
          {
            'id': 'sample',
            'name': id,
            'version': version,
            'repositoryId': id,
            'repositoryPriority': priority,
          },
      ],
      'repositories': [
        {
          'id': 'manual',
          'autoUpdate': false,
          'lastError': 'HTTP 503',
          'lastSyncedAt': 12000,
          'moduleCount': 3,
        },
        for (final id in ['community', 'custom', 'low']) {'id': id, 'name': id},
      ],
    });
    expect(store.entries.single.id, 'sample');
    expect(store.entries.single.repositoryLabel, '我的订阅源');
    final manual = store.repositories.first;
    expect(manual.moduleCount, 3);
    expect(manual.lastSyncedAt?.millisecondsSinceEpoch, 12000);
    expect(manual.lastError, 'HTTP 503');
    expect(manual.toJson(), isNot(contains('lastError')));
    expect(store.repositories[1].label, 'community');
    final updates = availableModuleUpdates(
      [const SourceModule(id: 'sample', name: 'Installed', version: '1.0.0')],
      store.updateEntries,
      {},
    );
    expect(updates.single.latest.repositoryId, 'custom');
  });

  test('备份替换目录成功后才保存订阅源，旧版备份保留现有配置', () async {
    SharedPreferences.setMockInitialValues({});
    final files = FailingBackupFiles(temporaryFiles().root);
    const manual = ModuleRepository(
      id: 'manual',
      name: '手动添加',
      url:
          'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json',
    );
    var settings = <ModuleRepository>[custom, manual];
    final expected = settings.map((repo) => repo.toJson()).toList();
    final saved = <List<ModuleRepository>>[];
    final store = await LocalStore.open(
      await SharedPreferences.getInstance(),
      files,
      moduleBackup: (
        load: () async => settings,
        save: (rows) async {
          saved.add(rows);
          settings = rows;
        },
      ),
    );
    addTearDown(store.dispose);
    final raw = await store.exportBackup(modules: ['restored']);
    final restored = store.validateBackup(raw);
    expect(restored['moduleRepositories'], expected);
    final legacy = {...restored}..remove('moduleRepositories');
    await store.importBackup(jsonEncode(legacy));
    expect(saved, isEmpty);
    store.takeRestoredModules();

    settings = [];
    final legacyRepositories = {
      ...restored,
      'moduleRepositories': [
        {'id': 'official', 'name': '旧官方仓库', 'url': manual.url},
        ...expected,
      ],
    };
    await store.importBackup(jsonEncode(legacyRepositories));
    expect(saved.single.map((repo) => repo.toJson()), expected);
    expect(
      store.validateBackup(await store.exportBackup())['moduleRepositories'],
      expected,
    );
    expect(store.takeRestoredModules(), ['restored']);

    files.fail = true;
    final reset = {...restored, 'moduleRepositories': []};
    await expectLater(
      store.importBackup(jsonEncode(reset)),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('原有记录已保留'),
        ),
      ),
    );
    expect(saved, hasLength(1));
    expect(settings.map((repo) => repo.toJson()), expected);
    expect(store.takeRestoredModules(), isEmpty);
  });

  test('恢复后保存订阅源失败时导出待提交配置，重新打开自动补齐且只提交一次', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final files = temporaryFiles();
    var settings = <ModuleRepository>[custom];
    var attempts = 0;
    final ModuleRepositoryBackup backup = (
      load: () async => settings,
      save: (rows) async {
        attempts++;
        if (attempts == 1) throw StateError('写入中断');
        settings = rows;
      },
    );
    final store = await LocalStore.open(
      preferences,
      files,
      moduleBackup: backup,
    );
    addTearDown(store.dispose);
    final raw = await store.exportBackup();
    settings = [];
    await store.importBackup(raw);
    expect(attempts, 1);
    expect(settings, isEmpty);
    final pending = await files.read('settings.json') as Map;
    expect(pending['pendingModuleRepositories'], [custom.toJson()]);
    final exported = jsonDecode(await store.exportBackup()) as Map;
    expect(exported, isNot(contains('pendingModuleRepositories')));
    expect(exported['moduleRepositories'], [custom.toJson()]);

    final reopened = await LocalStore.open(
      preferences,
      files,
      moduleBackup: backup,
    );
    addTearDown(reopened.dispose);
    expect(settings.single.toJson(), custom.toJson());
    expect(reopened.hasPendingModuleRepositories, isFalse);
    expect(
      await files.read('settings.json'),
      isNot(contains('pendingModuleRepositories')),
    );
    await reopened.reload();
    expect(attempts, 2);
  });

  test('backup rejects ambiguous, invalid, or oversized repository lists', () {
    final base = custom.toJson();
    for (final invalid in [
      null,
      {},
      [
        base,
        {...base, 'id': 'copy'},
      ],
      [
        base,
        {...base, 'url': 'https://different.example/index.json'},
      ],
      [
        {...base, 'url': 'ftp://example.com/index.json'},
      ],
      [
        {...base, 'name': '名' * 65},
      ],
      [
        {...base, 'note': '字' * 201},
      ],
      [
        {...base, 'enabled': 'true'},
      ],
      [
        for (var i = 0; i < 51; i++)
          {...base, 'id': 'r$i', 'url': 'https://example.com/$i'},
      ],
    ]) {
      expect(() => readModuleRepositoryBackup(invalid), throwsFormatException);
    }
    expect(readModuleRepositoryBackup([]), isEmpty);
  });

  test('旧内置订阅源在校验前跳过，且不计入自定义上限', () {
    final customRows = [
      for (var i = 0; i < customModuleRepositoryLimit; i++)
        {...custom.toJson(), 'id': 'r$i', 'url': 'https://example.com/$i'},
    ];
    final restored = readModuleRepositoryBackup([
      {'id': 'official'},
      ...customRows,
      {'id': 'official', 'priority': '过时字段'},
    ]);
    expect(restored.map((repo) => repo.toJson()), customRows);
    expect(
      readModuleRepositoryBackup([
        {'id': 'official'},
      ]),
      isEmpty,
    );
  });

  test('备份预览仅向管理员开放，切换用户时仍能清理暂存包', () async {
    final store = await openStore();
    await store.saveProfile(name: '访客', sources: [], download: false);
    final visitor = store.profiles.firstWhere((profile) => !profile.admin);
    final calls = <Map<String, dynamic>>[];
    final core = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        calls.add(input);
        return {
          'ok': true,
          'data': {
            'body': 'backup',
            'items': [
              {'id': 'local', 'name': '本地站源', 'token': 'prepared'},
            ],
          },
        };
      },
    )..access = store;
    final backup = await core.prepareBackupArchive('backup.zip');
    expect(backup.content, 'backup');
    expect(backup.packages!.modules['local']!.token, 'prepared');
    await store.switchProfile(visitor.id);
    await expectLater(
      core.prepareBackupArchive('other.zip'),
      throwsA(isA<AppFailure>()),
    );
    await expectLater(
      core.exportBackupArchive('backup'),
      throwsA(isA<AppFailure>()),
    );
    await expectLater(
      core.installModule('prepared', restoreId: 'local'),
      throwsA(isA<AppFailure>()),
    );
    await backup.packages!.discard();
    expect(calls.map((input) => input['action']), [
      'prepareBackupArchive',
      'discardModulePackages',
    ]);
    expect(calls.last['tokens'], ['prepared']);
  });

  test('准备模块时使用当前低功耗状态', () async {
    var lowPower = true;
    final requests = <bool>[];
    final core = NativeRepository(
      lowPower: () => lowPower,
      request: (body) async {
        requests.add(jsonDecode(body)['lowPower'] == true);
        return {
          'ok': true,
          'data': {'id': 'sample'},
        };
      },
    );
    await core.prepareModule(indexed: 'sample');
    lowPower = false;
    await core.prepareModule(indexed: 'sample');
    expect(requests, [true, false]);
  });

  test(
    'bridge passes the repository id and refresh options through to Go',
    () async {
      final calls = <Map<String, dynamic>>[];
      final core = NativeRepository(
        request: (body) async {
          final input = jsonDecode(body) as Map<String, dynamic>;
          calls.add(input);
          return {
            'ok': true,
            'data': {'id': 'sample', 'runtime': 'js'},
          };
        },
      );
      await core.moduleIndex(
        force: true,
        updatesOnly: true,
        repositoryId: 'my_repo',
      );
      final module = await core.prepareModule(
        indexed: 'sample',
        repositoryId: 'my_repo',
        repositoryUrl: custom.url,
        version: '2.0.0',
      );
      await core.saveModuleRepositories([custom]);
      expect(calls[0], {
        'action': 'moduleIndex',
        'force': true,
        'updatesOnly': true,
        'repositoryId': 'my_repo',
      });
      expect(calls[1]['repositoryId'], 'my_repo');
      expect(calls[1]['repositoryUrl'], custom.url);
      expect(calls[1]['version'], '2.0.0');
      expect(calls[1]['source'], 'sample');
      expect(calls[2]['repositories'], [custom.toJson()]);
      expect(module.id, 'sample');
    },
  );
}
