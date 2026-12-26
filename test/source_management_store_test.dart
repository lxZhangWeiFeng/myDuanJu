import 'dart:convert';

import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_snapshot.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CountingFiles extends MemoryFiles {
  var writes = 0;

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) {
    if (name == 'settings.json') writes++;
    return super.write(name, value, flush: flush);
  }
}

const _cinema = 'cinema';
const _audio = 'audio';
const _sourceSettingsLimit = 1000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SourceSite.install(const [
      SourceSite(hongguoSourceId, '红果', ''),
      SourceSite(_cinema, '影院', ''),
      SourceSite(_audio, '听书', ''),
    ]);
  });

  test(
    'source pins and groups persist for installed and missing modules',
    () async {
      final store = await openStore();
      await store.setSourcePinned(hongguoSourceId, true);
      await store.setSourcePinned('missing-module', true);
      await store.setSourceGroup(hongguoSourceId, ' 主力 ');
      await store.setSourceGroup(_cinema, '备用');
      await store.setSourceGroup('missing-module', '主力');
      await expectLater(
        store.setSourcePinned('../bad', true),
        throwsStateError,
      );
      await expectLater(store.setSourceGroup('../bad', '主力'), throwsStateError);
      await expectLater(
        store.setSourceGroup(_audio, '剧' * 25),
        throwsStateError,
      );
      await store.setSourceGroup(_audio, '👩‍👦' * 24);
      await store.setSourceGroup(_audio, '   ');

      final restarted = await restartStore(store);
      expect(restarted.pinnedSources, {hongguoSourceId, 'missing-module'});
      expect(restarted.isSourcePinned(hongguoSourceId), isTrue);
      expect(restarted.sourceGroupOf(hongguoSourceId), '主力');
      expect(restarted.sourceGroupOf(_audio), isEmpty);
      expect(restarted.customSourceGroupNames, ['主力', '备用']);
      await restarted.setSourcePinned(hongguoSourceId, false);
      expect(restarted.isSourcePinned(hongguoSourceId), isFalse);
    },
  );

  test('batch switches are saved once and reject invalid batches', () async {
    final files = _CountingFiles();
    final store = await openStore({}, null, files);
    var notifications = 0;
    store.addListener(() => notifications++);
    await store.setSourcesEnabledBatch([
      hongguoSourceId,
      _cinema,
      _cinema,
    ], false);
    expect(files.writes, 1);
    expect(notifications, 1);
    expect(store.sources.map((site) => site.id), [_audio]);
    await store.setSourcesEnabledBatch([hongguoSourceId, _cinema], false);
    await expectLater(
      store.setSourcesEnabledBatch([_audio, 'absent'], false),
      throwsStateError,
    );
    expect(files.writes, 1);
    expect(notifications, 1);
    expect(store.sourceEnabled(_audio), isTrue);
    final restarted = await restartStore(store);
    expect(restarted.sourceEnabled(hongguoSourceId), isFalse);
    expect(restarted.sourceEnabled(_cinema), isFalse);
    await restarted.setSourcesEnabledBatch([hongguoSourceId, _cinema], true);
    expect(files.writes, 2);
    expect(restarted.sources.length, 3);
  });

  test('source management refuses guests and locked administrators', () async {
    for (final initial in [
      viewerPreferences,
      {...viewerPreferences, 'activeProfile': 'default'},
    ]) {
      final files = _CountingFiles();
      final store = await openStore(initial, null, files);
      await expectLater(
        store.setSourcePinned(hongguoSourceId, true),
        throwsStateError,
      );
      await expectLater(
        store.setSourceGroup(hongguoSourceId, '主力'),
        throwsStateError,
      );
      await expectLater(
        store.setSourcesEnabledBatch([hongguoSourceId, _cinema], false),
        throwsStateError,
      );
      expect(() => store.prepareBackupModules('{}'), throwsStateError);
      expect(files.writes, 0);
    }
  });

  test(
    'source grouping round-trips through a backup and accepts older backups',
    () async {
      final store = await openStore();
      await store.setSourcePinned(hongguoSourceId, true);
      await store.setSourceGroup(_cinema, '主力');
      await store.setSourcesEnabledBatch([hongguoSourceId, _cinema], false);
      final raw = await store.exportBackup();
      final backup = jsonDecode(raw) as Map<String, dynamic>;
      expect(backup['pinnedSources'], [hongguoSourceId]);
      expect(backup['sourceGroups'], {_cinema: '主力'});
      expect(backup['sourceSwitches'], {
        hongguoSourceId: false,
        _cinema: false,
      });

      final restored = await openStore();
      await restored.importBackup(raw);
      expect(restored.pinnedSources, {hongguoSourceId});
      expect(restored.sourceGroupOf(_cinema), '主力');
      expect(restored.sourceEnabled(_cinema), isFalse);
      await restored.importBackup(
        jsonEncode(
          backup
            ..remove('pinnedSources')
            ..remove('sourceGroups'),
        ),
      );
      expect(restored.pinnedSources, {hongguoSourceId});
      expect(restored.sourceGroupOf(_cinema), '主力');
      await restored.importBackup(
        jsonEncode({...backup, 'pinnedSources': [], 'sourceGroups': {}}),
      );
      expect(restored.pinnedSources, isEmpty);
      expect(restored.sourceGroupOf(_cinema), isEmpty);
    },
  );

  test('ZIP 恢复保留站源开关，只提示缺少的站源，再次恢复时释放旧包', () async {
    final source = await openStore();
    await source.setSourceEnabled(_cinema, false);
    final raw = await source.exportBackup(modules: [_cinema, _audio]);
    final restored = await openStore();
    var discarded = 0;
    final BackupPackages packages = (
      modules: const {
        _cinema: SourceModule(id: _cinema, name: '影院', token: 'local'),
      },
      discard: () async {
        discarded++;
      },
    );
    await restored.importBackup(raw, packages: packages);
    expect(restored.sourceEnabled(_cinema), isFalse);
    expect(restored.restoredModules, [_cinema]);
    expect(restored.restoredPackages?.modules[_cinema]?.token, 'local');
    expect(discarded, 0);
    await restored.importBackup(raw);
    expect(discarded, 1);
    expect(restored.restoredPackages, isNull);
    expect(restored.takeRestoredModules(), [_cinema, _audio]);
  });

  test('重启后仅补装站源保留当前用户、记录和设置，不复用过期的暂存包', () async {
    final store = await openStore();
    final raw = await store.exportBackup(modules: [_cinema, _audio]);
    BackupPackages packages(String token) => (
      modules: {_cinema: SourceModule(id: _cinema, name: '影院', token: token)},
      discard: () async {},
    );
    await store.importBackup(raw, packages: packages('first'));
    final restarted = await restartStore(store);
    expect(restarted.restoredModules, isEmpty);
    await restarted.setThemeMode('dark');
    await restarted.rememberSearch('重启后的记录');
    await restarted.setSourceEnabled(_cinema, false);
    final before = await restarted.files.dump();
    final epoch = restarted.profileEpoch;
    expect(restarted.prepareBackupModules(raw, packages: packages('new')), [
      _cinema,
    ]);
    expect(restarted.prepareBackupModules(raw), [_cinema, _audio]);
    expect(
      restarted.prepareBackupModules(
        raw,
        packages: (modules: const {}, discard: () async {}),
      ),
      isEmpty,
    );
    expect(restarted.restoredModules, isEmpty);
    expect(restarted.restoredPackages, isNull);
    expect(restarted.profileEpoch, epoch);
    expect(restarted.sourceEnabled(_cinema), isFalse);
    expect(await restarted.files.dump(), before);
  });

  test('拒绝包含清单之外的站源的备份，不替换现有配置', () async {
    final store = await openStore();
    final raw = await store.exportBackup(modules: [_audio]);
    final before = await store.files.dump();
    final BackupPackages packages = (
      modules: const {
        _cinema: SourceModule(id: _cinema, name: '影院', token: 'local'),
      },
      discard: () async {},
    );
    expect(
      () => store.prepareBackupModules(raw, packages: packages),
      throwsFormatException,
    );
    await expectLater(
      store.importBackup(raw, packages: packages),
      throwsFormatException,
    );
    expect(await store.files.dump(), before);
    expect(store.restoredModules, isEmpty);
  });

  test('超过 100 个站源时可完整导出并恢复备份', () async {
    final ids = List.generate(125, (index) => 'module-$index');
    SourceSite.install([
      ...SourceSite.allValues,
      for (final id in ids) SourceSite(id, id, ''),
    ]);
    final store = await openStore();
    final order = ids.reversed.toList();
    final enabled = ids.take(4);
    final disabled = ids.skip(4);
    final switches = {
      for (final id in enabled) id: true,
      for (final id in disabled) id: false,
    };

    await store.setSourcesEnabledBatch(enabled, true);
    await store.setSourcesEnabledBatch(disabled, false);
    await store.setSourceOrder(order);
    for (final id in ids) {
      await store.setSourcePinned(id, true);
      await store.setSourceGroup(id, '批量导入');
    }

    final raw = await store.exportBackup(modules: ids);
    final backup = store.validateBackup(raw);
    expect(backup['sourceSwitches'], switches);
    expect(backup['sourceOrder'], order);
    expect(backup['pinnedSources'], ids);
    expect(backup['sourceGroups'], {for (final id in ids) id: '批量导入'});
    expect(backup['modules'], ids);

    final restored = await openStore();
    await restored.importBackup(raw);
    expect(restored.sourceOrder, order);
    expect(restored.pinnedSources, ids.toSet());
    expect(restored.takeRestoredModules(), ids);
    for (final id in ids) {
      expect(restored.sourceEnabled(id), switches[id], reason: id);
      expect(restored.sourceGroupOf(id), '批量导入', reason: id);
    }
    expect(restored.sourceEnabled(_cinema), isTrue);
  });

  test('清洗历史站源开关时优先保留已知站源和禁用项', () async {
    const offline = 'offline-module';
    const removed = 'removed-module';
    const invalid = '../bad';
    SourceSite.install([
      ...SourceSite.allValues,
      const SourceSite(offline, '离线站源', '', available: false),
      const SourceSite(invalid, '无效站源', ''),
    ]);
    final initial = await openStore();
    final oldIds = List.generate(_sourceSettingsLimit + 2, (i) => 'old-$i');
    const preferred = {
      _cinema: true,
      hongguoSourceId: false,
      offline: true,
      removed: false,
    };
    await initial.files.write('settings.json', {
      'sourceSwitches': {
        invalid: false,
        for (final id in oldIds) id: true,
        _audio: 'off',
        ...preferred,
      },
    });
    final store = await restartStore(initial);

    final backup = store.validateBackup(await store.exportBackup());
    expect(backup['sourceSwitches'], {
      for (final id in oldIds.take(_sourceSettingsLimit - preferred.length))
        id: true,
      ...preferred,
    });
    await expectLater(
      store.setSourcesEnabledBatch([_audio, invalid], false),
      throwsStateError,
    );
    expect(store.sourceEnabled(_audio), isTrue);

    await store.setSourceEnabled(_audio, false);
    final saved = await store.files.read('settings.json') as Map;
    expect(saved['sourceSwitches'], {
      for (final id in oldIds.take(_sourceSettingsLimit - preferred.length - 1))
        id: true,
      ...preferred,
      _audio: false,
    });
  });

  test('站源顺序、置顶、分组和模块列表导出时限制条目数', () async {
    final ids = List.generate(_sourceSettingsLimit + 1, (i) => 'module-$i');
    final limited = ids.take(_sourceSettingsLimit).toList();
    final overflowId = ids.last;
    final initial = await openStore();
    await initial.files.write('settings.json', {
      'sourceOrder': ['../bad', false, ids.first, ...ids],
      'pinnedSources': ['../bad', false, ids.first, ...ids],
      'sourceGroups': {
        '../bad': '无效分组',
        'invalid-group': false,
        for (final id in limited) id: '主力',
        overflowId: '历史分组',
      },
    });
    final store = await restartStore(initial);

    final raw = await store.exportBackup(
      modules: ['../bad', ids.first, ...ids],
    );
    final backup = store.validateBackup(raw);
    expect(store.sourceOrder, limited);
    expect(backup['sourceOrder'], limited);
    expect(backup['pinnedSources'], limited);
    expect(backup['sourceGroups'], {for (final id in limited) id: '主力'});
    expect(backup['modules'], limited);
    expect(store.sourceGroupOf(limited.last), '主力');
    expect(store.sourceGroupOf(overflowId), isEmpty);
    expect(store.customSourceGroupNames, ['主力']);

    const extra = 'extra-module';
    await expectLater(store.setSourcePinned(extra, true), throwsStateError);
    await expectLater(
      store.setSourceGroup(overflowId, '历史分组'),
      throwsStateError,
    );
    await store.setSourcePinned(ids.first, false);
    await store.setSourcePinned(extra, true);
    await store.setSourceGroup(ids.first, '');
    await store.setSourceGroup(overflowId, '历史分组');
    await store.setSourceOrder(ids.reversed.toList());

    final saved = await store.files.read('settings.json') as Map;
    expect(store.sourceGroupOf(overflowId), '历史分组');
    expect(saved['pinnedSources'], [...limited.skip(1), extra]);
    expect(saved['sourceGroups'], {
      for (final id in limited.skip(1)) id: '主力',
      overflowId: '历史分组',
    });
    expect(saved['sourceOrder'], ids.reversed.take(_sourceSettingsLimit));
  });

  test('备份校验和导入拒绝超过 1000 条的站源配置', () async {
    final store = await openStore();
    final backup = store.validateBackup(await store.exportBackup());
    final before = await store.files.dump();
    final ids = List.generate(_sourceSettingsLimit + 1, (i) => 'module-$i');
    final oversized = {
      'sourceSwitches': {for (final id in ids) id: false},
      'sourceOrder': ids,
      'pinnedSources': ids,
      'sourceGroups': {for (final id in ids) id: '主力'},
      'modules': ids,
    };
    for (final entry in oversized.entries) {
      final content = jsonEncode({...backup, entry.key: entry.value});
      expect(
        () => store.validateBackup(content),
        throwsFormatException,
        reason: entry.key,
      );
      await expectLater(
        store.importBackup(content),
        throwsFormatException,
        reason: entry.key,
      );
      expect(await store.files.dump(), before, reason: entry.key);
    }
  });

  test('backup rejects malformed source metadata before writing', () async {
    final files = _CountingFiles();
    final store = await openStore({}, null, files);
    final backup =
        jsonDecode(await store.exportBackup()) as Map<String, dynamic>;
    final before = await files.dump();
    for (final invalid in <Map<String, Object?>>[
      {'pinnedSources': null},
      {'pinnedSources': '../bad'},
      {
        'pinnedSources': [false, hongguoSourceId],
      },
      {
        'pinnedSources': ['../bad'],
      },
      {'sourceGroups': []},
      {
        'sourceGroups': {'../bad': '备用'},
      },
      {
        'sourceGroups': {_cinema: '  '},
      },
      {
        'sourceGroups': {_cinema: '剧' * 25},
      },
    ]) {
      await expectLater(
        store.importBackup(jsonEncode({...backup, ...invalid})),
        throwsFormatException,
      );
      expect(await files.dump(), before);
    }
  });

  test(
    'v1 snapshots migrate source pins and groups into local files',
    () async {
      final store = await openStore({
        LocalSnapshot.storageKey: jsonEncode({
          'version': 1,
          'values': {
            'profiles': jsonEncode([
              const LocalProfile(
                id: 'default',
                name: '管理员',
                admin: true,
              ).toJson(),
            ]),
            'pinnedSources': jsonEncode([
              hongguoSourceId,
              '../bad',
              hongguoSourceId,
            ]),
            'sourceGroups': jsonEncode({_cinema: ' 影院 ', '../bad': '无效'}),
          },
        }),
      });
      expect(store.configurationError, isNull);
      expect(store.pinnedSources, {hongguoSourceId});
      expect(store.customSourceGroupNames, ['影院']);
      expect(store.preferences.containsKey(LocalSnapshot.storageKey), isFalse);
    },
  );
}
