import 'dart:async';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/background_downloads.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/download_collections.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _RefreshRepository extends FakeRepository {
  Completer<List<DownloadJob>>? next;
  Object? refreshFailure;

  @override
  Future<List<DownloadJob>> downloads() async {
    downloadRequests++;
    if (next case final pending?) {
      next = null;
      return pending.future;
    }
    if (refreshFailure case final error?) throw error;
    return jobs ?? const [];
  }
}

class _WifiRepository extends FakeRepository {
  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    controls.add('$command|${ids.join(',')}');
    jobs = [
      for (final job in jobs ?? const <DownloadJob>[])
        if (ids.contains(job.id))
          downloadJob(
            job.drama,
            job.episode.number,
            state: command == 'pause' ? 'paused' : 'queued',
            progress: command == 'pause' ? job.progress : 0,
          )
        else
          job,
    ];
    notifyDownloadsChanged();
    return DownloadBatchResult(completed: ids);
  }
}

DownloadOverview _watch(FakeRepository repository, LocalStore store) {
  final overview = DownloadOverview(
    repository,
    store,
    interval: const Duration(hours: 1),
  );
  addTearDown(overview.dispose);
  return overview;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final first = drama('a', title: '剧甲');
  final second = drama('b', title: '剧乙');

  test(
    'Wi-Fi-only pauses cellular jobs and resumes only its own pause on Wi-Fi',
    () async {
      const channel = MethodChannel('duanju/device');
      var network = 'cellular';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => call.method == 'networkType' ? network : null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final store = await openStore();
      await store.setDownloadPreferences(
        const DownloadPreferences(wifiOnly: true),
      );
      final repository = _WifiRepository()
        ..jobs = [downloadJob(first, 1, state: 'downloading', progress: .5)];
      final overview = DownloadOverview(
        repository,
        store,
        interval: const Duration(milliseconds: 10),
      );
      addTearDown(overview.dispose);
      overview.watch();
      for (
        var attempt = 0;
        attempt < 30 && repository.controls.isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(overview.networkBlocked, isTrue);
      expect(repository.controls.single, 'pause|${downloadJob(first, 1).id}');
      expect(overview.jobs.single.state, 'paused');
      network = 'wifi';
      for (
        var attempt = 0;
        attempt < 30 && repository.controls.length < 2;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(repository.controls.last, 'resume|${downloadJob(first, 1).id}');
      expect(overview.networkBlocked, isFalse);
      expect(overview.jobs.single.state, 'queued');
    },
  );

  test(
    'background poll returns fresh jobs immediately after pause and resume',
    () async {
      var network = 'cellular';
      final policy = BackgroundDownloadPolicy(networkType: () async => network);
      final repo = _WifiRepository()
        ..jobs = [downloadJob(first, 1, state: 'downloading')];
      final paused = await policy.poll(repo, wifiOnly: () => true);
      expect(paused.changed, isTrue);
      expect(paused.jobs.single.state, 'paused');
      expect(paused.jobs.single.active, isFalse);
      expect(repo.downloadRequests, 2);
      network = 'wifi';
      final resumed = await policy.poll(repo, wifiOnly: () => true);
      expect(resumed.changed, isTrue);
      expect(resumed.jobs.single.active, isTrue);
      expect(repo.downloadRequests, 4);
      final stable = await policy.poll(repo, wifiOnly: () => true);
      expect(stable.changed, isFalse);
      expect(repo.downloadRequests, 5);
    },
  );

  test(
    'Android TV Ethernet is accepted by the device channel and background policy',
    () async {
      const channel = MethodChannel('duanju/device');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var network = 'ethernet';
      messenger.setMockMethodCallHandler(channel, (call) async => network);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(await AppDevice.networkType(), 'ethernet');
      expect(
        await AppDevice.downloadNetworkBlocked(true, mobile: true),
        isFalse,
      );
      final policy = BackgroundDownloadPolicy();
      final repo = _WifiRepository()
        ..jobs = [downloadJob(first, 1, state: 'downloading')];
      expect((await policy.poll(repo, wifiOnly: () => true)).changed, isFalse);
      network = 'cellular';
      expect(
        (await policy.poll(repo, wifiOnly: () => true)).jobs.single.state,
        'paused',
      );
      network = 'ethernet';
      expect(
        (await policy.poll(repo, wifiOnly: () => true)).jobs.single.active,
        isTrue,
      );
      expect(policy.hasPausedJobs, isFalse);
    },
  );

  test(
    'Android background Wi-Fi policy fails closed and resumes on confirmed Wi-Fi',
    () async {
      for (final unsafe in [
        'cellular',
        'none',
        'other',
        'unknown',
        'failure',
      ]) {
        var network = 'wifi';
        final policy = BackgroundDownloadPolicy(
          networkType: () async {
            if (network == 'failure') throw StateError('network query failed');
            return network;
          },
        );
        final repo = _WifiRepository()
          ..jobs = [
            downloadJob(first, 1, state: 'downloading'),
            downloadJob(second, 2, state: 'paused'),
          ];
        Future<bool> tick() => policy.update(
          wifiOnly: true,
          jobs: repo.jobs!,
          control: repo.controlDownloadBatch,
        );
        expect(await tick(), isFalse);
        network = unsafe;
        expect(await tick(), isTrue);
        expect(policy.blocked, isTrue);
        expect(policy.hasPausedJobs, isTrue);
        expect(await tick(), isFalse);
        network = 'wifi';
        expect(await tick(), isTrue);
        expect(policy.blocked, isFalse);
        expect(policy.hasPausedJobs, isFalse);
        expect(repo.controls, [
          'pause|${repo.jobs!.first.id}',
          'resume|${repo.jobs!.first.id}',
        ]);
        expect(repo.jobs!.last.state, 'paused');
      }
      expect(
        await AppDevice.downloadNetworkBlocked(
          true,
          mobile: false,
          read: () async => throw MissingPluginException(),
        ),
        isFalse,
      );
      expect(
        await AppDevice.downloadNetworkBlocked(
          false,
          mobile: true,
          read: () async => 'cellular',
        ),
        isFalse,
      );
    },
  );

  test(
    'deleting a Wi-Fi-paused job stops foreground polling without resume',
    () async {
      const channel = MethodChannel('duanju/device');
      var network = 'cellular';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => network);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = await openStore();
      await store.setDownloadPreferences(
        const DownloadPreferences(wifiOnly: true),
      );
      final repo = _WifiRepository()
        ..jobs = [downloadJob(first, 1, state: 'downloading')];
      final overview = _watch(repo, store);
      await pumpEventQueue();
      expect(overview.jobs.single.state, 'paused');
      expect(overview.polling, isTrue);
      repo.jobs = [];
      network = 'wifi';
      await overview.refresh();
      await pumpEventQueue();
      expect(overview.polling, isFalse);
      expect(repo.controls.single, startsWith('pause|'));
    },
  );

  test(
    'background drops deleted, completed and rejected resumes and reaches idle',
    () async {
      var network = 'cellular';
      final policy = BackgroundDownloadPolicy(networkType: () async => network);
      final repo = _WifiRepository()
        ..jobs = [
          for (var i = 1; i <= 3; i++) downloadJob(first, i, state: 'queued'),
        ];
      await policy.update(
        wifiOnly: true,
        jobs: repo.jobs!,
        control: repo.controlDownloadBatch,
      );
      expect(policy.hasPausedJobs, isTrue);
      final rejected = repo.jobs!.last;
      repo.jobs = [downloadJob(first, 2), rejected];
      network = 'wifi';
      var resumes = 0;
      for (var i = 0; i < 6; i++) {
        final changed = await policy.update(
          wifiOnly: true,
          jobs: repo.jobs!,
          control: (command, ids) async {
            expect(command, 'resume');
            expect(ids, [rejected.id]);
            resumes++;
            return DownloadBatchResult(
              failures: {rejected.id: '下载任务不存在，请刷新列表'},
            );
          },
        );
        expect(policy.hasPausedJobs, isFalse);
        expect(
          policy.shouldStop(active: false, work: 0, changed: changed),
          i == 5,
        );
      }
      expect(resumes, 1);
    },
  );

  test('summarizes running and finished jobs', () async {
    final repository = FakeRepository()
      ..jobs = [
        downloadJob(first, 1, bytes: 300 << 20),
        downloadJob(first, 2, state: 'queued', progress: 0),
        downloadJob(second, 5, state: 'downloading', progress: .45),
      ];
    final overview = _watch(repository, await openStore());
    await pumpEventQueue();

    expect(overview.active, 2);
    expect(overview.current?.drama.id, second.id);
    expect(overview.current?.episode.number, 5);
    expect(overview.completed, 1);
    expect(overview.completedBytes, 300 << 20);
  });

  test('notifies only when the jobs change', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final overview = _watch(repository, await openStore());
    var changes = 0;
    overview.addListener(() => changes++);
    await pumpEventQueue();
    await overview.refresh();
    expect(changes, 1);

    repository.jobs = [downloadJob(first, 1, state: 'queued', progress: 0)];
    await overview.refresh();
    expect(changes, 2);
    expect(overview.active, 1);

    repository.jobs = [
      downloadJob(
        first,
        1,
        state: 'queued',
        progress: 0,
        revision: 1,
        danmakuCached: true,
        danmakuCount: 15,
      ),
    ];
    await overview.refresh();
    expect(changes, 3);
    expect(overview.jobs.single.danmakuCached, isTrue);
    expect(overview.jobs.single.danmakuCount, 15);
  });

  test(
    'refresh failure preserves jobs and is cleared by a successful retry',
    () async {
      final repository = _RefreshRepository()..jobs = [downloadJob(first, 1)];
      final overview = _watch(repository, await openStore());
      await pumpEventQueue();
      repository.refreshFailure = StateError('offline');
      await overview.refresh();
      expect(overview.error, contains('offline'));
      expect(overview.jobs.single.drama.id, first.id);
      repository.refreshFailure = null;
      repository.jobs = [downloadJob(second, 2)];
      await overview.refresh();
      expect(overview.error, isNull);
      expect(overview.jobs.single.drama.id, second.id);
    },
  );

  test(
    'concurrent refreshes share work and drain exactly one queued refresh',
    () async {
      final repository = _RefreshRepository()..jobs = [downloadJob(first, 1)];
      final overview = _watch(repository, await openStore());
      await pumpEventQueue();
      final before = repository.downloadRequests;
      final pending = Completer<List<DownloadJob>>();
      repository.next = pending;
      final refreshes = [
        overview.refresh(),
        overview.refresh(),
        overview.refresh(),
      ];
      expect(repository.downloadRequests, before + 1);
      repository.jobs = [downloadJob(second, 2)];
      pending.complete([downloadJob(first, 1)]);
      await Future.wait(refreshes);
      expect(repository.downloadRequests, before + 2);
      expect(overview.jobs.single.drama.id, second.id);
      expect(overview.error, isNull);
    },
  );

  test('an old account refresh cannot publish a delayed error', () async {
    final repository = _RefreshRepository()..jobs = [downloadJob(first, 1)];
    final store = await openStore({
      ...viewerPreferences,
      'activeProfile': 'default',
      'forceLogin': false,
    });
    final overview = _watch(repository, store);
    await pumpEventQueue();
    final pending = Completer<List<DownloadJob>>();
    repository.next = pending;
    final old = overview.refresh();
    repository.jobs = [downloadJob(second, 2)];
    await store.switchProfile('viewer');
    await pumpEventQueue();
    pending.completeError(StateError('stale failure'));
    await old;
    expect(overview.error, isNull);
    expect(overview.jobs, isEmpty);
  });

  test('users without download permission are never polled', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final overview = _watch(repository, await openStore(viewerPreferences));
    await pumpEventQueue();

    expect(repository.downloadRequests, 0);
    expect(overview.completed, 0);
    expect(overview.polling, isFalse);
  });

  test(
    'stops polling when idle and resumes automatically on active changes',
    () async {
      final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
      final store = await openStore();
      final overview = DownloadOverview(
        repository,
        store,
        interval: const Duration(milliseconds: 25),
      );
      addTearDown(overview.dispose);
      await pumpEventQueue();

      expect(repository.downloadRequests, 1);
      expect(overview.polling, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, 1);

      repository.jobs = [
        downloadJob(first, 1),
        downloadJob(second, 2, state: 'downloading', progress: .2),
      ];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();

      expect(overview.active, 1);
      expect(overview.polling, isTrue);
      final beforeTick = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, greaterThan(beforeTick));

      repository.jobs = [
        downloadJob(first, 1),
        downloadJob(second, 2, state: 'paused', progress: .5),
      ];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();

      expect(overview.active, 0);
      expect(overview.polling, isFalse);
      final afterPause = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, afterPause);
    },
  );

  test(
    'watches foreground subscribers, pauses in background when idle, and refreshes on resume',
    () async {
      final repository = FakeRepository()..jobs = const [];
      final overview = DownloadOverview(
        repository,
        await openStore(),
        interval: const Duration(milliseconds: 25),
      );
      addTearDown(overview.dispose);
      await pumpEventQueue();

      expect(overview.polling, isFalse);
      final initialRequests = repository.downloadRequests;

      overview.watch();
      await pumpEventQueue();
      expect(overview.polling, isTrue);
      expect(repository.downloadRequests, greaterThan(initialRequests));

      overview.setForeground(false);
      expect(overview.polling, isFalse);
      final pausedRequests = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, pausedRequests);

      repository.jobs = [downloadJob(first, 1)];
      overview.setForeground(true);
      await pumpEventQueue();
      expect(overview.polling, isTrue);
      expect(overview.completed, 1);

      overview.unwatch();
      expect(overview.polling, isFalse);

      repository.jobs = [downloadJob(first, 1, state: 'downloading')];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();
      expect(overview.polling, isTrue);

      overview.setForeground(false);
      expect(overview.polling, isTrue);
    },
  );

  test('unrelated store changes do not trigger download refreshes', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final store = await openStore();
    final overview = _watch(repository, store);
    await pumpEventQueue();

    expect(repository.downloadRequests, 1);
    await store.setThemeMode('dark');
    await store.saveWatch(watching(first, position: 15), quiet: true);
    await pumpEventQueue();

    expect(repository.downloadRequests, 1);
    expect(overview.polling, isFalse);
  });
}
