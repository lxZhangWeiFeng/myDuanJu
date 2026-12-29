import 'dart:async';
import 'dart:io';

import 'package:duanju_app/follow_actions.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ControlledFiles extends MemoryFiles {
  Completer<void>? barrier;
  bool fail = false;
  int batches = 0;

  @override
  Future<void> writeBatch(Map<String, Object?> files) async {
    batches++;
    await barrier?.future;
    if (fail) throw const FileSystemException('write failed');
    await super.writeBatch(files);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final show = drama('follow', episodes: 30);

  test('setFavorite is idempotent inside the serialized write queue', () async {
    final files = _ControlledFiles();
    final store = await openStore(const {}, null, files);
    var notices = 0;
    store.followListenable.addListener(() => notices++);
    await Future.wait([
      store.setFavorite(show, following: true),
      store.setFavorite(show, following: true),
    ]);
    expect(store.favorites, hasLength(1));
    expect(files.batches, 1);
    expect(notices, 1);
    await Future.wait([
      store.setFavorite(show, following: false),
      store.setFavorite(show, following: false),
    ]);
    expect(store.favorites, isEmpty);
    expect(files.batches, 2);
    expect(notices, 2);
  });

  test(
    'cancel undo restores unread follow state and original drama on reload',
    () async {
      final store = await openStore();
      const state = FollowState(
        knownEpisodes: 38,
        readEpisodes: 30,
        seasonsSeeded: true,
        seasonsCataloged: true,
        seriesSeasons: {
          'hongguo:season2': SeriesSeasonNotice(
            id: 'hongguo:season2',
            title: 'second',
            season: 2,
            unit: '季',
            read: false,
          ),
        },
        seriesCatalog: [
          SeriesSeasonEntry(id: 'hongguo:follow', season: 1),
          SeriesSeasonEntry(id: 'hongguo:season2', season: 2),
        ],
      );
      await store.restoreFavorite(show, state);
      final change = (await changeFollow(
        store,
        drama('follow', title: 'new metadata'),
      ))!;
      expect(change.wasFollowing, isTrue);
      expect(store.isFavorite(show.id), isFalse);
      expect(await change.undo(), isTrue);
      expect(await change.undo(), isFalse);
      await store.reload();
      expect(store.favorites.single.title, show.title);
      expect(store.following(show.id)?.newEpisodes, 8);
      expect(store.following(show.id)?.seasonsSeeded, isTrue);
      expect(store.following(show.id)?.seasonsCataloged, isTrue);
      expect(
        store.following(show.id)?.unreadSeasons.single.id,
        'hongguo:season2',
      );
      expect(store.following(show.id)?.seriesCatalog, state.seriesCatalog);
      await store.restoreFavorite(show, const FollowState(knownEpisodes: 100));
      expect(store.following(show.id)?.newEpisodes, 8);
    },
  );

  test(
    'per-drama protection ignores double taps but permits other dramas',
    () async {
      final files = _ControlledFiles();
      final store = await openStore(const {}, null, files);
      files.barrier = Completer<void>();
      final first = changeFollow(store, show);
      expect(await changeFollow(store, show), isNull);
      final other = changeFollow(store, drama('other'));
      files.barrier!.complete();
      files.barrier = null;
      expect(await first, isNotNull);
      expect(await other, isNotNull);
      expect(store.favorites, hasLength(2));
      expect(files.batches, 2);
    },
  );

  test('undo is one-shot even before the first undo write completes', () async {
    final files = _ControlledFiles();
    final store = await openStore(const {}, null, files);
    final change = (await changeFollow(store, show))!;
    expect(change.wasFollowing, isFalse);
    files.barrier = Completer<void>();
    final first = change.undo();
    expect(await change.undo(), isFalse);
    expect(await changeFollow(store, show), isNull);
    files.barrier!.complete();
    files.barrier = null;
    expect(await first, isTrue);
    expect(await change.undo(), isFalse);
    expect(store.isFavorite(show.id), isFalse);
    expect(files.batches, 2);
  });

  test(
    'failed changes release protection and failed undo keeps saved state',
    () async {
      final files = _ControlledFiles();
      final store = await openStore(const {}, null, files);
      files.fail = true;
      await expectLater(changeFollow(store, show), throwsStateError);
      expect(store.isFavorite(show.id), isFalse);
      files.fail = false;
      final change = (await changeFollow(store, show))!;
      files.fail = true;
      await expectLater(change.undo(), throwsStateError);
      expect(await change.undo(), isFalse);
      files.fail = false;
      await store.reload();
      expect(store.isFavorite(show.id), isTrue);
      expect(await changeFollow(store, show), isNotNull);
      expect(store.isFavorite(show.id), isFalse);
    },
  );

  test('undo does not cross account or source permission changes', () async {
    final store = await openStore({
      ...viewerPreferences,
      'activeProfile': 'default',
      'forceLogin': false,
    });
    final change = (await changeFollow(store, show))!;
    await store.setSourceEnabled(show.source, false);
    expect(await change.undo(), isFalse);
    await store.setSourceEnabled(show.source, true);
    await store.switchProfile('viewer');
    expect(await change.undo(), isFalse);
    expect(store.isFavorite(show.id), isFalse);
  });
}
