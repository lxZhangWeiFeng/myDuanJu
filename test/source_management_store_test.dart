import 'dart:convert';

import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_snapshot.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CountingFiles extends MemoryFiles {
  var writes = 0;

  @override
  Future<void> write(String name, Object? value) {
    if (name == 'settings.json') writes++;
    return super.write(name, value);
  }
}

const _cinema = 'cinema';
const _audio = 'audio';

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
