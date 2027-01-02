import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/content_translation.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_snapshot.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:duanju_app/telegram_controller.dart';
import 'package:duanju_app/telegram_models.dart';
import 'package:duanju_app/telegram_store.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _channel = TelegramChannel(
  id: 'tg:7',
  channelId: 7,
  accessHash: 9007199254740997,
  title: '频道',
  topMessageId: 100,
  unreadCount: 4,
);
const _message = ChannelMessage(
  id: 100,
  channelId: 7,
  date: 123,
  groupedId: 9007199254740995,
  messageIds: [99, 100],
  text: '😀中文',
  entities: [MessageEntity(type: 'bold', offset: 2, length: 2)],
  media: [
    ChannelMedia(
      kind: 'video',
      mediaKey: 'test-media',
      streamUrl: 'http://127.0.0.1:1234/tg/test',
      fileSize: 5368709120,
      duration: 12.5,
      supportsStreaming: true,
    ),
  ],
  forwardedFrom: ChannelForward(title: '来源', channelId: 9, postId: 5),
  replyTo: ChannelReply(
    messageId: 80,
    senderName: 'Sender',
    excerpt: 'reply',
    hasMedia: true,
  ),
  linkPreview: ChannelLinkPreview(url: 'https://example.com', title: 'Link'),
  poll: ChannelPoll(
    question: 'Question',
    options: [
      ChannelPollOption(text: 'Answer', voters: 5, chosen: true, correct: true),
    ],
  ),
  reactions: [ChannelReaction(emoticon: '👍', count: 3, chosen: true)],
);

TelegramFeedKey _key(
  int id, {
  String query = '',
  TelegramMediaFilter filter = TelegramMediaFilter.all,
  String hashtag = '',
}) => (channelId: id, query: query, filter: filter, hashtag: hashtag);

class _TelegramRepository extends FakeRepository {
  final directoryCursors = <TelegramDialogCursor?>[];
  final canceledReads = <TelegramReadScope?>[];
  final mediaPrefetches = <String>[];
  final snapshotRequests = <List<int>>[];
  Completer<TelegramDialogsResult>? pendingDialogs;
  Completer<List<TelegramChannel>>? pendingSnapshots;
  List<TelegramChannel> snapshots = const [];
  Completer<void>? pendingPrefetch;

  @override
  Future<void> tgPrefetchMedia(String mediaKey) async {
    mediaPrefetches.add(mediaKey);
    if (pendingPrefetch case final pending?) await pending.future;
  }

  @override
  Future<TelegramDialogsResult> tgDialogs({
    int limit = 40,
    TelegramDialogCursor? cursor,
  }) {
    directoryCursors.add(cursor);
    return pendingDialogs?.future ??
        super.tgDialogs(limit: limit, cursor: cursor);
  }

  @override
  Future<List<TelegramChannel>> tgChannelSnapshots(
    List<TelegramChannel> channels,
  ) {
    snapshotRequests.add(channels.map((channel) => channel.channelId).toList());
    return pendingSnapshots?.future ?? Future.value(snapshots);
  }

  @override
  Future<void> cancelTelegramReads({TelegramReadScope? scope}) async {
    canceledReads.add(scope);
  }

  Completer<TelegramMessagesResult>? pending;
  Completer<List<ChannelMessage>>? pendingHydration;
  final pendingHydrations = <int, Completer<List<ChannelMessage>>>{};
  bool failMessages = false;
  final messageRequests =
      <
        ({
          int id,
          int offset,
          String query,
          TelegramMediaFilter filter,
          String hashtag,
          bool private,
        })
      >[];
  @override
  Future<TelegramMessagesResult> tgMessages(
    int channelId, {
    int accessHash = 0,
    int offsetId = 0,
    int limit = 30,
    String query = '',
    TelegramMediaFilter mediaFilter = TelegramMediaFilter.all,
    String hashtag = '',
    bool private = false,
  }) {
    messageRequests.add((
      id: channelId,
      offset: offsetId,
      query: query,
      filter: mediaFilter,
      hashtag: hashtag,
      private: private,
    ));
    if (failMessages) return Future.error(StateError('messages unavailable'));
    return pending?.future ??
        super.tgMessages(
          channelId,
          accessHash: accessHash,
          offsetId: offsetId,
          limit: limit,
          query: query,
          mediaFilter: mediaFilter,
          hashtag: hashtag,
          private: private,
        );
  }

  @override
  Future<List<ChannelMessage>> tgMessagesByIds(
    int channelId,
    List<int> messageIds, {
    int accessHash = 0,
    bool private = false,
  }) {
    final result = super.tgMessagesByIds(
      channelId,
      messageIds,
      accessHash: accessHash,
      private: private,
    );
    return pendingHydrations[channelId]?.future ??
        pendingHydration?.future ??
        result;
  }
}

class _AuthRepository extends FakeRepository {
  Completer<TelegramAuthStatus>? pendingStatus;
  Completer<TelegramAuthStatus>? pendingAuth;
  bool failLogout = false;

  @override
  Future<TelegramAuthStatus> tgStatus() {
    telegramRequests.add('tgStatus');
    return pendingStatus?.future ?? Future.value(telegramStatus);
  }

  @override
  Future<TelegramAuthStatus> tgAuthStartQr() {
    telegramRequests.add('tgAuthStartQr');
    return pendingAuth?.future ?? Future.value(telegramStatus);
  }

  @override
  Future<TelegramAuthStatus> tgAuthCancel() async {
    telegramRequests.add('tgAuthCancel');
    return telegramStatus = const TelegramAuthStatus(
      state: TelegramAuthState.loggedOut,
      configured: true,
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthLogout() async {
    telegramRequests.add('tgAuthLogout');
    telegramStatus = const TelegramAuthStatus(
      state: TelegramAuthState.loggedOut,
      configured: true,
    );
    if (failLogout) throw StateError('remote logout failed');
    return telegramStatus;
  }
}

class _ChannelFiles extends MemoryFiles {
  int channelWrites = 0;
  bool failChannelWrite = false;

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) async {
    if (name.endsWith('/channels.json')) {
      channelWrites++;
      if (failChannelWrite) throw const FileSystemException('Write failed');
    }
    await super.write(name, value, flush: flush);
  }
}

Future<void> _subscribeChannels(LocalStore store, FakeRepository repository) =>
    store.saveChannelPreferences({
      for (final channel in repository.telegramChannels)
        channel.channelId: store.telegram
            .preference(channel.channelId)
            .copyWith(subscription: channel),
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Go JSON fields match Dart models and preserve int64 and UTF-16', () {
    final source =
        File('native/core/app_telegram_models.go').readAsStringSync() +
        File('native/core/app_telegram_channels.go').readAsStringSync();
    final models = <String, Map<String, dynamic>>{
      'telegramUser': const TelegramUser().toJson(),
      'telegramAuthStatus': const TelegramAuthStatus().toJson(),
      'telegramChannel': _channel.toJson(),
      'telegramEntity': const MessageEntity(
        type: 'pre',
        offset: 2,
        length: 2,
        url: 'https://example.com',
        language: 'go',
        userId: 1,
        documentId: 2,
        collapsed: true,
      ).toJson(),
      'telegramMedia': _message.media.first.toJson(),
      'telegramForward': _message.forwardedFrom!.toJson(),
      'telegramReply': _message.replyTo!.toJson(),
      'telegramLinkPreview': _message.linkPreview!.toJson(),
      'telegramPollOption': _message.poll!.options.first.toJson(),
      'telegramPoll': _message.poll!.toJson(),
      'telegramReaction': const ChannelReaction(documentId: 1).toJson(),
      'telegramMessage': _message.toJson(),
      'telegramMessagesResult': const TelegramMessagesResult().toJson(),
      'telegramDialogsResult': const TelegramDialogsResult().toJson(),
      'telegramDialogCursor': const TelegramDialogCursor().toJson(),
      'telegramResolvedChannel': const TelegramResolvedChannel(
        inviteHash: 'invite',
      ).toJson(),
    };
    for (final entry in models.entries) {
      final body = RegExp(
        'type ${entry.key}'
        r' struct \{(.*?)\n\}',
        dotAll: true,
      ).firstMatch(source)!.group(1)!;
      final fields = RegExp(
        r'json:"(\w+)',
      ).allMatches(body).map((match) => match.group(1)).toSet();
      expect(entry.value.keys.toSet(), fields, reason: entry.key);
    }
    final decoded = ChannelMessage.fromJson(
      jsonDecode(jsonEncode(_message.toJson())) as Map<String, dynamic>,
    );
    expect(decoded.toJson(), _message.toJson());
    expect(decoded.groupedId, 9007199254740995);
    expect(decoded.media.single.fileSize, 5368709120);
    expect(
      decoded.text.substring(
        decoded.entities.single.offset,
        decoded.entities.single.offset + decoded.entities.single.length,
      ),
      '中文',
    );
    expect(
      TelegramChannel.fromJson(_channel.toJson()).accessHash,
      9007199254740997,
    );
    expect(
      () => TelegramAuthStatus.fromJson({
        ...const TelegramAuthStatus().toJson(),
        'state': 'unknown',
      }),
      throwsStateError,
    );
    expect(
      () => TelegramChannel.fromJson({..._channel.toJson(), 'channelId': '7'}),
      throwsA(isA<TypeError>()),
    );
  });

  test(
    'all tg actions serialize parameters and decode actual native shapes',
    () async {
      final requests = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          final input = jsonDecode(body) as Map<String, dynamic>;
          requests.add(input);
          final action = input['action'] as String;
          final Object data = switch (action) {
            'tgDialogs' => TelegramDialogsResult(
              items: [_channel],
              hasMore: true,
              nextCursor: const TelegramDialogCursor(
                offsetId: 1,
                peerKind: 'channel',
                peerId: 7,
              ),
            ).toJson(),
            'tgChannelSnapshots' => {
              'items': [_channel.toJson()],
            },
            'tgMessages' => const TelegramMessagesResult(
              items: [_message],
              nextOffsetId: 99,
              hasMore: true,
            ).toJson(),
            'tgResolveChannel' => const TelegramResolvedChannel(
              channel: _channel,
              messages: [_message],
              joined: true,
            ).toJson(),
            'tgJoinChannel' => {
              'joined': true,
              'requestPending': false,
              'channelId': 7,
              'channel': _channel.toJson(),
            },
            'tgMessagesByIds' => [_message.toJson()],
            'tgLeaveChannel' ||
            'tgMarkRead' ||
            'tgClearMedia' ||
            'tgPrefetchMedia' ||
            'tgCancelSaves' => true,
            'tgSaveMedia' => {
              'file': '/downloads/video.mp4',
              'bytes': 5368709120,
            },
            'tgTestConnection' => {
              'connected': true,
              'latencyMs': 15,
              'transport': 'tcp',
            },
            _ => const TelegramAuthStatus(
              state: TelegramAuthState.loggedOut,
              configured: true,
            ).toJson(),
          };
          return {'ok': true, 'data': data};
        },
      );
      expect((await repository.tgStatus()).configured, isTrue);
      await repository.tgSaveCredentials(apiId: 1, apiHash: 'a' * 32);
      expect((await repository.tgTestConnection()).latencyMs, 15);
      await repository.tgAuthStartQr();
      await repository.tgAuthSendCode('+12345678900');
      await repository.tgAuthVerifyCode('12345');
      await repository.tgAuthVerifyPassword('test-password');
      await repository.tgAuthCancel();
      await repository.tgAuthLogout();
      final dialogs = await repository.tgDialogs(
        cursor: const TelegramDialogCursor(
          offsetId: 20,
          peerKind: 'channel',
          peerId: 7,
        ),
      );
      expect(dialogs.items.single.channelId, 7);
      expect(dialogs.nextCursor!.peerId, 7);
      expect(
        (await repository.tgChannelSnapshots([_channel])).single.channelId,
        7,
      );
      expect(
        (await repository.tgResolveChannel(
          '@channel',
          private: true,
        )).messages.single.id,
        100,
      );
      expect((await repository.tgJoinChannel('@channel')).channelId, 7);
      expect(
        TelegramJoinResult.fromJson({
          'joined': false,
          'requestPending': true,
        }).channelId,
        0,
      );
      await repository.tgLeaveChannel(7, accessHash: _channel.accessHash);
      final messages = await repository.tgMessages(
        7,
        accessHash: _channel.accessHash,
        offsetId: 100,
        limit: 20,
        query: 'query',
        mediaFilter: TelegramMediaFilter.video,
        hashtag: 'tag',
        private: true,
      );
      expect(messages.items.single.toJson(), _message.toJson());
      await repository.tgMarkRead(7, 100, accessHash: _channel.accessHash);
      expect(
        (await repository.tgSaveMedia(
          'key',
          file: '/downloads/video.mp4',
          private: true,
        )).bytes,
        5368709120,
      );
      expect(
        (await repository.tgMessagesByIds(
          7,
          [99, 100],
          accessHash: _channel.accessHash,
          private: true,
        )).single.id,
        100,
      );
      await repository.tgClearMedia();
      await repository.tgClearMedia(privateOnly: true, channelIds: [7, 8]);
      await repository.cancelTelegramSaves();
      await repository.tgPrefetchMedia('next-media');
      await repository.tgPrefetchMedia('');
      expect(
        requests
            .where((input) => input['action'] == 'tgPrefetchMedia')
            .map((input) => input['mediaKey']),
        ['next-media', ''],
      );
      expect(
        requests
            .map((input) => input['action'] as String)
            .where((action) => action.startsWith('tg'))
            .toSet(),
        hasLength(21),
      );
      expect(
        requests.lastWhere((input) => input['action'] == 'tgClearMedia'),
        containsPair('channelIds', [7, 8]),
      );
      expect(
        requests.lastWhere((input) => input['action'] == 'tgClearMedia'),
        containsPair('private', true),
      );
      for (final action in [
        'tgResolveChannel',
        'tgMessages',
        'tgMessagesByIds',
        'tgChannelSnapshots',
        'tgSaveMedia',
      ]) {
        expect(
          requests.singleWhere((input) => input['action'] == action),
          containsPair('private', true),
        );
      }
      final input = requests.singleWhere(
        (input) => input['action'] == 'tgMessages',
      );
      expect(input, containsPair('mediaFilter', 'video'));
      expect(input, containsPair('accessHash', 9007199254740997));
      expect(input, containsPair('hashtag', 'tag'));
      expect(NativeRepository.telegramApiId, isEmpty);
      expect(NativeRepository.telegramApiHash, isEmpty);
    },
  );

  test(
    'profile store persists all channel preferences, groups and bookmarks',
    () async {
      final store = await openStore();
      await store.saveChannelGroup(
        const ChannelGroup(id: 'news', name: '新闻', order: 2),
      );
      const preference = ChannelPreference(
        groupId: 'news',
        alias: '别名',
        pinned: true,
        muted: true,
        order: 9,
        includeInAll: false,
        blurMedia: true,
        autoTranslate: true,
        defaultView: ChannelViewMode.gallery,
        lastReadMessageId: 90,
      );
      await store.saveChannelPreference(7, preference);
      await store.setChannelBookmark(_message, true);
      final restarted = await restartStore(store);
      expect(restarted.telegram.preference(7).toJson(), preference.toJson());
      expect(
        restarted.telegram.bookmarks.single.message.toJson(),
        _message.sanitizedForStorage().toJson(),
      );
      expect(
        await store.persistence.read('users/default/channels.json'),
        isA<Map>(),
      );
      await restarted.setChannelGroupVisible('news', false);
      expect(restarted.telegram.groupVisible('news'), isFalse);
      await restarted.saveProfile(
        name: '访客',
        sources: const [],
        download: true,
      );
      final other = restarted.profiles.singleWhere((profile) => !profile.admin);
      await restarted.switchProfile(other.id);
      expect(restarted.telegram.preferences, isEmpty);
      expect(restarted.telegram.bookmarks, isEmpty);
      await restarted.saveChannelPreference(
        7,
        const ChannelPreference(alias: '另一个用户'),
      );
      await restarted.switchProfile('default');
      expect(restarted.telegram.preference(7).alias, '别名');
      await restarted.removeChannelGroup('news');
      expect(restarted.telegram.preference(7).groupId, isEmpty);
      await restarted.setChannelBookmark(_message, false);
      expect(restarted.telegram.bookmarks, isEmpty);
    },
  );

  test('batch preferences commit once and notify once', () async {
    final files = _ChannelFiles();
    final store = await openStore(const {}, null, files);
    await store.saveChannelGroup(const ChannelGroup(id: 'news', name: '新闻'));
    await store.saveChannelPreference(
      9,
      const ChannelPreference(alias: 'keep'),
    );
    var notifications = 0, syncs = 0;
    store.telegramListenable.addListener(() => notifications++);
    store.addSyncListener((_) => syncs++);
    files.channelWrites = 0;
    final updates = {
      7: const ChannelPreference(groupId: 'news', order: 1),
      8: const ChannelPreference(
        visibility: ChannelVisibility.hidden,
        order: 0,
      ),
    };
    final pending = store.saveChannelPreferences(updates);
    updates.clear();
    await pending;
    expect(files.channelWrites, 1);
    expect(notifications, 1);
    expect(syncs, 1);
    expect(store.telegram.preference(7).groupId, 'news');
    expect(store.telegram.preference(8).visibility, ChannelVisibility.hidden);
    expect(store.telegram.preference(9).alias, 'keep');
    expect(
      await files.read('users/default/channels.json'),
      store.telegram.toJson(),
    );
    await store.saveChannelPreferences({});
    expect(files.channelWrites, 1);
    expect(notifications, 1);
    expect(syncs, 1);
  });

  test(
    'read cursors update unread counts without full notifications or writes',
    () async {
      final files = _ChannelFiles();
      final store = await openStore(const {}, null, files);
      final repository = FakeRepository()..telegramChannels = [_channel];
      await _subscribeChannels(store, repository);
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      var storeChanges = 0, controllerChanges = 0, readChanges = 0;
      final syncs = <bool>[];
      store.telegramListenable.addListener(() => storeChanges++);
      store.channelReadListenable.addListener(() => readChanges++);
      controller.addListener(() => controllerChanges++);
      store.addSyncListener(syncs.add);
      files.channelWrites = 0;
      expect(controller.unreadCount.value, 4);
      final update = store.updateChannelReadCursor(7, 100);
      expect(store.telegram.preference(7).lastReadMessageId, 100);
      expect(controller.unreadCount.value, 0);
      await update;
      await store.updateChannelReadCursor(7, 120);
      await store.updateChannelReadCursor(7, 110);
      expect(readChanges, 2);
      expect(storeChanges, 0);
      expect(controllerChanges, 0);
      expect(files.channelWrites, 0);
      expect(syncs, isEmpty);
      await store.flushPendingWrites();
      expect(files.channelWrites, 1);
      expect(syncs, [false]);
      expect(
        await files.read('users/default/channels.json'),
        store.telegram.toJson(),
      );
      await store.flushPendingWrites();
      expect(files.channelWrites, 1);
    },
  );

  test(
    'read cursors survive write failure and flush before switching users',
    () async {
      final files = _ChannelFiles();
      final store = await openStore(const {}, null, files);
      await store.updateChannelReadCursor(7, 100);
      files.failChannelWrite = true;
      await expectLater(store.flushPendingWrites(), throwsStateError);
      expect(store.telegram.preference(7).lastReadMessageId, 100);
      files.failChannelWrite = false;
      await store.flushPendingWrites();
      expect(
        await files.read('users/default/channels.json'),
        store.telegram.toJson(),
      );
      await store.updateChannelReadCursor(7, 150);
      await store.saveProfile(
        name: 'reader',
        sources: const [],
        download: true,
      );
      final profile = store.profiles.singleWhere((profile) => !profile.admin);
      await store.switchProfile(profile.id);
      expect(store.telegram.preference(7).lastReadMessageId, 0);
      await store.switchProfile('default');
      expect(store.telegram.preference(7).lastReadMessageId, 150);
    },
  );

  test('full replacements discard old pending channel read cursors', () async {
    final files = _ChannelFiles();
    final store = await openStore(const {}, null, files);
    for (final sync in [false, true]) {
      await store.updateChannelReadCursor(7, 100);
      await store.updateChannelReadCursor(8, 90);
      final incoming = TelegramStore(
        preferences: {
          7: const ChannelPreference(alias: 'incoming', lastReadMessageId: 12),
        },
      ).toJson();
      files.channelWrites = 0;
      if (sync) {
        expect(
          await store.applySyncChannels(incoming, epoch: store.profileEpoch),
          isTrue,
        );
      } else {
        await store.importChannels(jsonEncode(incoming));
      }
      expect(store.telegram.preference(7).lastReadMessageId, 12);
      expect(store.telegram.preference(7).alias, 'incoming');
      expect(store.telegram.preferences.containsKey(8), isFalse);
      await store.flushPendingWrites();
      expect(files.channelWrites, 1);
      expect(
        await files.read('users/default/channels.json'),
        store.telegram.toJson(),
      );
    }
  });

  test(
    'preference save consumes merged cursors without a second disk write',
    () async {
      final files = _ChannelFiles();
      final store = await openStore(const {}, null, files);
      await store.updateChannelReadCursor(7, 120);
      files.channelWrites = 0;
      await store.saveChannelPreference(
        7,
        const ChannelPreference(alias: 'saved'),
      );
      expect(store.telegram.preference(7).lastReadMessageId, 120);
      expect(files.channelWrites, 1);
      await store.flushPendingWrites();
      expect(files.channelWrites, 1);
      await Future<void>.delayed(const Duration(milliseconds: 5100));
      expect(files.channelWrites, 1);
    },
  );

  test(
    'media prefetch stays idle before activation and cancels at lifecycle boundaries',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository();
      final controller = TelegramController(repository, store);
      controller.status = const TelegramAuthStatus(
        state: TelegramAuthState.authorized,
      );
      await controller.prefetchMedia('idle');
      expect(repository.mediaPrefetches, isEmpty);
      controller.setTabActive(true);
      await controller.prefetchMedia('first');
      expect(repository.mediaPrefetches, ['first']);
      controller.setTabActive(false);
      await controller.cancelMediaPrefetch();
      expect(repository.mediaPrefetches, ['first', '']);
      controller.setTabActive(true);
      await controller.prefetchMedia('second');
      controller.setForeground(false);
      await controller.cancelMediaPrefetch();
      expect(repository.mediaPrefetches, ['first', '', 'second', '']);
      await controller.prefetchMedia('background');
      expect(repository.mediaPrefetches.last, '');
      controller.setForeground(true);
      await controller.prefetchMedia('third');
      controller.dispose();
      await controller.cancelMediaPrefetch();
      expect(repository.mediaPrefetches, [
        'first',
        '',
        'second',
        '',
        'third',
        '',
      ]);
    },
  );

  test('privacy changes cancel pending media prefetch', () async {
    final store = await openStore();
    final repository = _TelegramRepository();
    final controller = TelegramController(repository, store);
    addTearDown(controller.dispose);
    controller.status = const TelegramAuthStatus(
      state: TelegramAuthState.authorized,
    );
    controller.setTabActive(true);
    await controller.prefetchMedia('public-media');
    await store.setIncognitoBrowse('all');
    await controller.cancelMediaPrefetch();
    expect(repository.mediaPrefetches, ['public-media', '']);
  });

  test(
    'media prefetch cancellation remains available after the profile is locked',
    () async {
      final store = await openStore({
        'profiles': jsonEncode([
          LocalProfile(
            id: 'default',
            name: '管理员',
            admin: true,
            salt: '0' * 32,
            pinHash: '1' * 64,
          ).toJson(),
        ]),
      });
      final requests = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        request: (body) async {
          requests.add(jsonDecode(body) as Map<String, dynamic>);
          return {'ok': true, 'data': true};
        },
      )..access = store;
      await expectLater(
        repository.tgPrefetchMedia('blocked'),
        throwsA(isA<AppFailure>()),
      );
      expect(requests, isEmpty);
      await repository.tgPrefetchMedia('');
      expect(requests.single['action'], 'tgPrefetchMedia');
      expect(requests.single['mediaKey'], '');
    },
  );

  test(
    'prefetch cancellation follows an in flight request and skips stale queued sources',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..pendingPrefetch = Completer<void>();
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      controller.status = const TelegramAuthStatus(
        state: TelegramAuthState.authorized,
      );
      controller.setTabActive(true);
      final first = controller.prefetchMedia('first');
      await Future<void>.delayed(Duration.zero);
      final stale = controller.prefetchMedia('stale');
      final canceled = controller.cancelMediaPrefetch();
      repository.pendingPrefetch!.complete();
      await Future.wait([first, stale, canceled]);
      expect(repository.mediaPrefetches, ['first', '']);
    },
  );

  test(
    'batch validation and write failures leave all preferences intact',
    () async {
      final files = _ChannelFiles();
      final store = await openStore(const {}, null, files);
      await store.saveChannelPreferences({
        7: const ChannelPreference(alias: 'original'),
        8: const ChannelPreference(order: 4),
      });
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        9,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      store.lockChannelVault();
      final before = store.telegram.toJson();
      final persisted = files.contents['users/default/channels.json'];
      var notifications = 0, syncs = 0;
      store.telegramListenable.addListener(() => notifications++);
      store.addSyncListener((_) => syncs++);
      files.channelWrites = 0;
      for (final invalid in [
        {8: const ChannelPreference(groupId: 'missing')},
        {0: const ChannelPreference()},
      ]) {
        await expectLater(
          store.saveChannelPreferences({
            7: const ChannelPreference(alias: 'changed'),
            ...invalid,
          }),
          throwsArgumentError,
        );
      }
      for (final invalid in [
        {8: const ChannelPreference(visibility: ChannelVisibility.vault)},
        {9: const ChannelPreference()},
      ]) {
        await expectLater(
          store.saveChannelPreferences({
            7: const ChannelPreference(alias: 'changed'),
            ...invalid,
          }),
          throwsStateError,
        );
      }
      expect(files.channelWrites, 0);
      expect(store.telegram.toJson(), before);
      files.failChannelWrite = true;
      await expectLater(
        store.saveChannelPreferences({
          7: const ChannelPreference(alias: 'changed'),
          8: const ChannelPreference(order: 0),
        }),
        throwsStateError,
      );
      expect(files.channelWrites, 1);
      expect(store.telegram.toJson(), before);
      expect(files.contents['users/default/channels.json'], persisted);
      expect(notifications, 0);
      expect(syncs, 0);
    },
  );

  test(
    'vault PIN is salted, checked and reset across profile changes',
    () async {
      final store = await openStore();
      await expectLater(store.setChannelVaultPin('123'), throwsArgumentError);
      await store.setChannelVaultPin('4826');
      final salt = store.telegram.vaultSalt;
      expect(salt, hasLength(32));
      expect(store.telegram.vaultPinHash, hasLength(64));
      expect(store.telegram.vaultPinHash, isNot(contains('4826')));
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      store.lockChannelVault();
      await expectLater(
        store.saveChannelPreference(7, const ChannelPreference()),
        throwsStateError,
      );
      await expectLater(store.unlockChannelVault('0000'), throwsStateError);
      expect(store.channelVaultUnlocked, isFalse);
      await store.unlockChannelVault('4826');
      expect(store.channelVaultUnlocked, isTrue);
      await store.setChannelVaultPin('4826');
      expect(store.telegram.vaultSalt, isNot(salt));
      final restarted = await restartStore(store);
      expect(restarted.channelVaultUnlocked, isFalse);
      await restarted.unlockChannelVault('4826');
      await restarted.switchProfile('default');
      expect(restarted.channelVaultUnlocked, isFalse);
    },
  );

  test(
    'vault PIN cannot be cleared while it is the only unlock method',
    () async {
      final store = await openStore();
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      final hash = store.telegram.vaultPinHash;
      await expectLater(store.setChannelVaultPin(''), throwsStateError);
      expect(store.telegram.vaultPinHash, hash);
      await store.saveChannelPreference(7, const ChannelPreference());
      await store.setChannelVaultPin('');
      expect(store.telegram.vaultPinHash, isEmpty);
    },
  );

  test(
    'backup and channel import export whitelist safe data and retain old historyTab',
    () async {
      final store = await openStore({
        'historyTab': false,
        'plugin_secret': 'keep-local',
      });
      expect(store.historyTab, isFalse);
      expect(LocalSnapshot.owns('channels'), isFalse);
      await store.saveChannelPreference(
        7,
        const ChannelPreference(alias: 'saved'),
      );
      await store.setChannelBookmark(_message, true);
      await store.setChannelVaultPin('9876');
      final exported = await store.exportChannels();
      for (final key in [
        'apiHash',
        'api_hash',
        'session',
        'vaultPinHash',
        'vaultSalt',
      ]) {
        expect(exported, isNot(contains(key)));
      }
      final backup = await store.exportBackup();
      expect(backup, contains('channels'));
      expect(backup, isNot(contains('vaultPinHash')));
      expect(backup, isNot(contains(store.telegram.vaultPinHash)));
      await store.saveChannelPreference(
        7,
        const ChannelPreference(alias: 'changed'),
      );
      await store.importBackup(backup);
      expect(store.telegram.preference(7).alias, 'saved');
      expect(store.historyTab, isFalse);
      expect(store.telegram.vaultPinHash, isEmpty);
      final incoming = jsonDecode(exported) as Map<String, dynamic>;
      incoming['api_hash'] = 'must-never-export';
      incoming['session'] = 'must-never-export';
      await store.importChannels(jsonEncode(incoming));
      expect(
        await store.exportChannels(),
        isNot(contains('must-never-export')),
      );
      final oldBackup = jsonDecode(backup) as Map<String, dynamic>;
      for (final library in (oldBackup['libraries'] as Map).values) {
        (library as Map).remove('channels');
      }
      await store.importBackup(jsonEncode(oldBackup));
      expect(store.telegram.preferences, isEmpty);
      expect(store.historyTab, isFalse);
    },
  );

  test(
    'sync channels merge groups preferences bookmarks and deletions safely',
    () async {
      final store = await openStore();
      await store.saveChannelGroup(
        const ChannelGroup(id: 'news', name: '新闻', visible: false),
      );
      await store.saveChannelPreference(
        7,
        const ChannelPreference(
          groupId: 'news',
          visibility: ChannelVisibility.hidden,
        ),
      );
      await store.setChannelBookmark(_message, true);
      final exported = await store.exportSyncChannels();
      final shard = createTelegramSyncShard(
        TelegramStore.fromJson(exported),
        'local',
      );
      final decoded = SyncShard.decodeGzip(
        'channels',
        shard.encodeGzip(),
        expectedHash: shard.hash,
      );
      expect(
        telegramStoreFromShard(decoded).toJson(includeVaultLock: false),
        exported,
      );
      final newer = SyncShard('channels', {
        'groups/news': const SyncField(
          null,
          HybridClock(physicalMs: 100, nodeId: 'remote'),
          deleted: true,
        ),
        'bookmarks/7:100': const SyncField(
          null,
          HybridClock(physicalMs: 100, nodeId: 'remote'),
          deleted: true,
        ),
      });
      final merged = telegramStoreFromShard(mergeSyncShards(decoded, newer));
      expect(merged.groups, isEmpty);
      expect(merged.preference(7).groupId, isEmpty);
      expect(merged.bookmarks, isEmpty);
      expect(
        await store.applySyncChannels(
          merged.toJson(includeVaultLock: false),
          epoch: store.profileEpoch,
        ),
        isTrue,
      );
      final oldEpoch = store.profileEpoch;
      await store.switchProfile('default');
      expect(await store.applySyncChannels(exported, epoch: oldEpoch), isFalse);
      final poisoned = SyncShard('channels', {
        'preferences/7': SyncField({
          ...const ChannelPreference().toJson(),
          'api_hash': 'secret',
        }, const HybridClock(physicalMs: 1, nodeId: 'remote')),
      });
      expect(
        SyncShard.decodeGzip('channels', poisoned.encodeGzip()).fields,
        isEmpty,
      );
    },
  );

  test(
    'controller filters visible groups and unread badge and sorts pinned channels',
    () async {
      final store = await openStore();
      final repository = FakeRepository()
        ..telegramChannels = [
          for (var id = 1; id <= 5; id++)
            TelegramChannel(
              id: 'tg:$id',
              channelId: id,
              topMessageId: 100,
              unreadCount: id,
            ),
        ];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await store.saveChannelGroup(
        const ChannelGroup(id: 'hidden', name: '分组', visible: false),
      );
      await store.saveChannelPreference(
        2,
        const ChannelPreference(muted: true, pinned: true),
      );
      await store.saveChannelPreference(
        3,
        const ChannelPreference(visibility: ChannelVisibility.hidden),
      );
      await store.saveChannelPreference(
        4,
        const ChannelPreference(groupId: 'hidden'),
      );
      await store.setChannelVaultPin('1234');
      await store.saveChannelPreference(
        5,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      await _subscribeChannels(store, repository);
      store.lockChannelVault();
      expect(controller.channelsFor().map((channel) => channel.channelId), [
        2,
        1,
      ]);
      expect(controller.unreadCount.value, 1);
      expect(
        controller.channels.map((channel) => channel.channelId),
        isNot(contains(5)),
      );
      await store.setChannelGroupVisible('hidden', true);
      expect(controller.unreadCount.value, 5);
      await controller.markRead(
        repository.telegramChannels.first,
        100,
        remote: false,
      );
      expect(controller.unreadCount.value, 4);
      expect(repository.telegramRequests, isNot(contains('tgMarkRead')));
      expect(
        controller.channelsFor(visibility: ChannelVisibility.vault),
        isEmpty,
      );
    },
  );

  test(
    'controller paginates and searches only the requested channel',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [
          _channel,
          const TelegramChannel(id: 'tg:8', channelId: 8),
        ];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      repository.telegramPages[7] = const TelegramMessagesResult(
        items: [_message],
        nextOffsetId: 99,
        hasMore: true,
      );
      await controller.loadMessages(_key(7));
      repository.telegramPages[7] = const TelegramMessagesResult(
        items: [_message, ChannelMessage(id: 98, channelId: 7, date: 120)],
        nextOffsetId: 98,
      );
      await controller.loadMessages(_key(7));
      expect(repository.messageRequests.last.offset, 99);
      expect(controller.feed(_key(7)).items.map((message) => message.id), [
        100,
        98,
      ]);
      repository.telegramPages[8] = const TelegramMessagesResult(
        items: [ChannelMessage(id: 1, channelId: 8, date: 200)],
      );
      await controller.loadMessages(_key(8));
      expect(controller.feed(_key(8)).items.single.id, 1);
      await store.saveChannelPreference(
        8,
        const ChannelPreference(includeInAll: false),
      );
      expect(controller.feed(_key(7)).items.map((message) => message.id), [
        100,
        98,
      ]);
      await controller.loadMessages(
        _key(
          7,
          query: 'query',
          filter: TelegramMediaFilter.video,
          hashtag: 'tag',
        ),
      );
      expect(repository.messageRequests.last.query, 'query');
      expect(repository.messageRequests.last.filter, TelegramMediaFilter.video);
      expect(repository.messageRequests.last.hashtag, 'tag');
      expect(controller.feed(_key(7)).items, hasLength(2));
    },
  );

  test(
    'in-flight messages are discarded after profile switch and vault lock',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()..telegramChannels = [_channel];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      repository.pending = Completer<TelegramMessagesResult>();
      final pending = controller.loadMessages(_key(7));
      await store.switchProfile('default');
      repository.pending!.complete(
        const TelegramMessagesResult(items: [_message]),
      );
      await pending;
      expect(controller.channels.single.channelId, 7);
      expect(controller.feed(_key(7)).items, isEmpty);
      expect(controller.unreadCount.value, _channel.unreadCount);
      await store.setChannelVaultPin('2468');
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      await _subscribeChannels(store, repository);
      repository.pending = Completer<TelegramMessagesResult>();
      final private = controller.loadMessages(_key(7));
      store.lockChannelVault();
      repository.pending!.complete(
        const TelegramMessagesResult(items: [_message]),
      );
      await private;
      expect(controller.feed(_key(7)).items, isEmpty);
      await expectLater(controller.loadMessages(_key(7)), throwsStateError);
    },
  );

  test('authorization states and translation reuse shared cache', () async {
    final store = await openStore();
    final repository = FakeRepository();
    var translations = 0;
    final translation = ContentTranslation(
      supportedOverride: true,
      checkModel: () async => true,
      translateText: (text) async {
        translations++;
        return 'translated';
      },
    );
    translation.sync(true);
    await Future<void>.delayed(Duration.zero);
    final controller = TelegramController(
      repository,
      store,
      translation: translation,
    );
    addTearDown(controller.dispose);
    await controller.saveCredentials(apiId: 1, apiHash: 'a' * 32);
    expect(controller.status.configured, isTrue);
    for (final state in [
      TelegramAuthState.qrWaiting,
      TelegramAuthState.codeSent,
      TelegramAuthState.passwordRequired,
      TelegramAuthState.authorized,
    ]) {
      repository.telegramStatus = TelegramAuthStatus(
        state: state,
        configured: true,
      );
      await controller.syncStatus();
      expect(controller.status.state, state);
    }
    expect(await controller.translate(_message), 'translated');
    expect(await controller.translate(_message), 'translated');
    expect(translations, 1);
    translation.sync(false);
  });

  test(
    'status polling runs only while Telegram is connecting or waiting for QR',
    () async {
      final store = await openStore();
      final repository = FakeRepository()
        ..telegramStatus = const TelegramAuthStatus(
          state: TelegramAuthState.loggedOut,
          configured: true,
        );
      final controller = TelegramController(
        repository,
        store,
        pollInterval: const Duration(milliseconds: 5),
      );
      addTearDown(controller.dispose);
      controller.setTabActive(true);
      controller.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        repository.telegramRequests
            .where((action) => action == 'tgStatus')
            .length,
        1,
      );
      repository.telegramStatus = const TelegramAuthStatus(
        state: TelegramAuthState.qrWaiting,
        configured: true,
      );
      await controller.syncStatus();
      final before = repository.telegramRequests.length;
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(repository.telegramRequests.length, greaterThan(before));
      for (final state in [
        TelegramAuthState.authorized,
        TelegramAuthState.loggedOut,
        TelegramAuthState.unconfigured,
        TelegramAuthState.codeSent,
        TelegramAuthState.passwordRequired,
        TelegramAuthState.error,
      ]) {
        controller.setForeground(false);
        await Future<void>.delayed(Duration.zero);
        repository.telegramStatus = TelegramAuthStatus(
          state: state,
          configured: true,
        );
        await controller.syncStatus();
        controller.setForeground(true);
        await Future<void>.delayed(Duration.zero);
        final count = repository.telegramRequests.length;
        await Future<void>.delayed(const Duration(milliseconds: 15));
        expect(repository.telegramRequests.length, count, reason: state.name);
      }
      controller.setForeground(false);
      final count = repository.telegramRequests.length;
      controller.setForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(repository.telegramRequests.length, count + 1);
    },
  );

  test(
    'Telegram starts only in its active tab and stops polling when hidden',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..telegramStatus = const TelegramAuthStatus(
          state: TelegramAuthState.qrWaiting,
          configured: true,
        );
      final controller = TelegramController(
        repository,
        store,
        pollInterval: const Duration(milliseconds: 5),
      );
      addTearDown(controller.dispose);
      controller.setForeground(true);
      expect(repository.telegramRequests, isEmpty);
      controller.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(repository.telegramRequests, isEmpty);
      controller.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        repository.telegramRequests
            .where((action) => action == 'tgStatus')
            .length,
        greaterThan(1),
      );
      controller.setTabActive(false);
      expect(repository.canceledReads, contains(TelegramReadScope.bookmarks));
      final count = repository.telegramRequests.length;
      controller.setForeground(false);
      controller.setForeground(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(repository.telegramRequests.length, count);
      controller.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(repository.telegramRequests.length, greaterThan(count));
    },
  );

  test(
    'directory never preloads messages and history cache is bounded',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [
          for (var id = 1; id <= 10; id++) TelegramChannel(channelId: id),
        ];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      expect(repository.messageRequests, isEmpty);
      for (var id = 1; id <= 10; id++) {
        repository.telegramPages[id] = TelegramMessagesResult(
          items: [ChannelMessage(channelId: id, id: id)],
        );
        await controller.loadMessages(_key(id));
      }
      expect(controller.feed(_key(1)).items, isEmpty);
      expect(controller.feed(_key(6)).items, isNotEmpty);
      expect(controller.feed(_key(10)).items.single.channelId, 10);
    },
  );

  test(
    'incognito reading does not persist a cursor or send a remote read receipt',
    () async {
      final store = await openStore();
      final repository = FakeRepository()..telegramChannels = [_channel];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      await store.setIncognitoBrowse('all');
      await controller.markRead(_channel, 100);
      expect(store.telegram.preference(7).lastReadMessageId, 0);
      expect(repository.telegramRequests, isNot(contains('tgMarkRead')));
    },
  );

  test('Telegram proxy group roundtrips', () {
    final settings = const ResourceSettings().withSourceProxy(
      'telegram',
      const SourceProxy('manual', 'socks5://127.0.0.1:1080'),
    );
    expect(
      ResourceSettings.fromJson(
        settings.toJson(),
      ).sourceProxies['telegram']!.url,
      'socks5://127.0.0.1:1080',
    );
  });

  test(
    'native bridge enforces profile browsing download and credential permissions',
    () async {
      final store = await openStore(viewerPreferences);
      var requests = 0;
      final repository = NativeRepository(
        request: (body) async {
          requests++;
          return {'ok': true, 'data': const TelegramAuthStatus().toJson()};
        },
      )..access = store;
      await repository.tgStatus();
      expect(requests, 1);
      await expectLater(
        repository.tgSaveCredentials(apiId: 1, apiHash: 'a' * 32),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(repository.tgAuthStartQr(), throwsA(isA<AppFailure>()));
      await expectLater(
        repository.tgJoinChannel('@channel'),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        repository.tgLeaveChannel(7),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        repository.tgMarkRead(7, 100),
        throwsA(isA<AppFailure>()),
      );
      await expectLater(
        repository.tgSaveMedia('media'),
        throwsA(isA<AppFailure>()),
      );
      expect(requests, 1);
      final admin = await openStore();
      await admin.saveProfile(
        name: 'No browse',
        sources: const [],
        download: true,
        browse: false,
      );
      await admin.switchProfile(
        admin.profiles.singleWhere((profile) => !profile.admin).id,
      );
      repository.access = admin;
      await expectLater(repository.tgDialogs(), throwsA(isA<AppFailure>()));
      expect(requests, 1);
    },
  );

  test(
    'private area can reuse profile password and relocks with profile',
    () async {
      final store = await openStore();
      await store.saveProfile(
        id: 'default',
        name: 'Admin',
        sources: const [],
        download: true,
        pin: '123456',
      );
      await store.unlockChannelVault('123456');
      expect(store.channelVaultUnlocked, isTrue);
      expect(store.telegram.vaultPinHash, isEmpty);
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      store.lock();
      expect(store.channelVaultUnlocked, isFalse);
      expect(store.telegram.preferences, isEmpty);
      await store.switchProfile('default', pin: '123456');
      expect(store.channelVaultUnlocked, isFalse);
      await store.unlockChannelVault('123456');
      expect(store.channelVaultUnlocked, isTrue);
    },
  );

  test(
    'corrupt channel storage is marked incomplete for safe cloud recovery',
    () async {
      final files = MemoryFiles();
      final store = await openStore(const {}, null, files);
      await files.write('users/default/channels.json', {
        'schema': 1,
        'groups': 'broken',
      });
      await store.reload();
      expect(store.incompleteSyncShards, contains('channels'));
      expect(store.telegram.preferences, isEmpty);
      expect(
        (await files.read('users/default/channels.json') as Map)['groups'],
        'broken',
      );
      expect(
        await store.applySyncChannels(
          const TelegramStore().toJson(includeVaultLock: false),
          epoch: store.profileEpoch,
        ),
        isTrue,
      );
      await store.markSyncShardsRestored({
        'channels',
      }, epoch: store.profileEpoch);
      expect(store.incompleteSyncShards, isNot(contains('channels')));
    },
  );

  test(
    'locked vault blocks export backup and destructive imports but permits background sync',
    () async {
      final store = await openStore();
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      await store.setChannelBookmark(_message, true);
      final original = await store.exportChannels();
      store.lockChannelVault();
      await expectLater(store.exportChannels(), throwsStateError);
      await expectLater(store.exportBackup(), throwsStateError);
      expect((await store.exportSyncChannels())['bookmarks'], hasLength(1));
      await expectLater(
        store.importChannels(jsonEncode(const TelegramStore().toJson())),
        throwsStateError,
      );
      final changed = jsonDecode(original) as Map<String, dynamic>;
      (changed['preferences'] as Map)['7'] = const ChannelPreference().toJson();
      await expectLater(
        store.importChannels(jsonEncode(changed)),
        throwsStateError,
      );
      final changedBookmark = jsonDecode(original) as Map<String, dynamic>;
      changedBookmark['bookmarks'] = <Object>[];
      await expectLater(
        store.importChannels(jsonEncode(changedBookmark)),
        throwsStateError,
      );
      final unchangedVault = jsonDecode(original) as Map<String, dynamic>;
      (unchangedVault['preferences'] as Map)['8'] = const ChannelPreference(
        alias: 'public',
      ).toJson();
      await store.importChannels(jsonEncode(unchangedVault));
      expect(store.telegram.preference(8).alias, 'public');
      final empty = await openStore();
      await expectLater(empty.importChannels(original), throwsStateError);
      await store.unlockChannelVault('4826');
      expect(await store.exportBackup(), contains('channels'));
    },
  );

  test('backup isolates malformed channel data for every profile', () async {
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    await store.saveProfile(name: 'viewer', sources: const [], download: false);
    final viewer = store.profiles.singleWhere((profile) => !profile.admin).id;
    await files.write('users/default/channels.json', {
      'schema': 1,
      'groups': 'broken',
    });
    files.contents['users/$viewer/channels.json'] = 'not json';
    final backup =
        jsonDecode(await store.exportBackup()) as Map<String, dynamic>;
    for (final library in (backup['libraries'] as Map).values) {
      expect(
        TelegramStore.fromJson(
          Map<String, dynamic>.from((library as Map)['channels'] as Map),
        ).preferences,
        isEmpty,
      );
    }
  });

  test(
    'administrator vault restrictions survive restart import sync and backup restore',
    () async {
      final store = await openStore();
      await store.saveProfile(
        name: 'viewer',
        sources: const [],
        download: false,
      );
      final viewer = store.profiles.singleWhere((profile) => !profile.admin).id;
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      final backup = await store.exportBackup();
      await store.switchProfile(viewer);
      await store.setChannelBookmark(_message, true);
      final restarted = await restartStore(store);
      expect(restarted.isChannelRestricted(7), isTrue);
      final repository = FakeRepository()
        ..telegramChannels = [_channel, const TelegramChannel(channelId: 8)];
      final controller = TelegramController(repository, restarted);
      addTearDown(controller.dispose);
      await _subscribeChannels(restarted, repository);
      expect(controller.channels.map((channel) => channel.channelId), [8]);
      expect(controller.channelsFor().map((channel) => channel.channelId), [8]);
      expect(controller.bookmarks, isEmpty);
      expect(controller.feed(_key(7)).items, isEmpty);
      await expectLater(controller.loadMessages(_key(7)), throwsStateError);
      await controller.hydrateBookmarks(items: controller.bookmarks);
      expect(repository.telegramHydrationRequests, isEmpty);
      await restarted.switchProfile('default');
      await restarted.unlockChannelVault('4826');
      await restarted.importChannels(
        jsonEncode(const TelegramStore().toJson()),
      );
      await restarted.switchProfile(viewer);
      expect(restarted.isChannelRestricted(7), isFalse);
      await restarted.switchProfile('default');
      await restarted.applySyncChannels(
        TelegramStore(
          preferences: {
            8: const ChannelPreference(visibility: ChannelVisibility.vault),
          },
        ).toJson(includeVaultLock: false),
        epoch: restarted.profileEpoch,
      );
      await restarted.switchProfile(viewer);
      expect(restarted.isChannelRestricted(8), isTrue);
      await restarted.switchProfile('default');
      await restarted.importBackup(backup);
      await restarted.switchProfile(viewer);
      expect(restarted.isChannelRestricted(7), isTrue);
      expect(restarted.isChannelRestricted(8), isFalse);
    },
  );

  test(
    'unreadable administrator channel policy keeps guest access closed',
    () async {
      final files = MemoryFiles();
      final store = await openStore(const {}, null, files);
      await store.saveProfile(
        name: 'viewer',
        sources: const [],
        download: false,
      );
      await store.switchProfile(
        store.profiles.singleWhere((profile) => !profile.admin).id,
      );
      await files.write('users/default/channels.json', {
        'schema': 1,
        'groups': 'broken',
      });
      final restarted = await restartStore(store);
      expect(restarted.isChannelRestricted(7), isTrue);
      expect(restarted.isChannelRestricted(8), isTrue);
    },
  );

  test('bookmark hydration keeps an album in a single native batch', () async {
    final store = await openStore();
    final messages = [
      for (var id = 1; id <= 99; id++) ChannelMessage(channelId: 7, id: id),
      const ChannelMessage(
        channelId: 7,
        id: 105,
        groupedId: 10,
        messageIds: [100, 101, 102, 103, 104, 105],
      ),
    ];
    await store.importChannels(
      jsonEncode(
        TelegramStore(
          bookmarks: [
            for (final message in messages)
              ChannelBookmark(message: message, createdAt: 1),
          ],
        ).toJson(),
      ),
    );
    final repository = FakeRepository()
      ..telegramChannels = [_channel]
      ..telegramPages[7] = TelegramMessagesResult(items: messages);
    final controller = TelegramController(repository, store);
    addTearDown(controller.dispose);
    await _subscribeChannels(store, repository);
    await controller.hydrateBookmarks(items: controller.bookmarks);
    expect(
      repository.telegramHydrationRequests.map((request) => request.ids.length),
      [99, 6],
    );
    expect(controller.hydratedBookmark(controller.bookmarks.last)!.messageIds, [
      100,
      101,
      102,
      103,
      104,
      105,
    ]);
  });

  test('bookmarks reject runtime tokens and URLs from storage and WebDAV', () {
    final clean = _message.sanitizedForStorage();
    expect(clean.media.single.mediaKey, isEmpty);
    expect(clean.media.single.streamUrl, isEmpty);
    expect(clean.media.single.thumbUrl, isEmpty);
    expect(clean.media.single.fileSize, _message.media.single.fileSize);
    for (final key in ['mediaKey', 'thumbUrl', 'streamUrl']) {
      final value = ChannelBookmark(message: clean, createdAt: 1).toJson();
      ((value['message'] as Map)['media'] as List).single[key] =
          'http://169.254.169.254/private';
      expect(() => ChannelBookmark.fromJson(value), throwsFormatException);
      final poisoned = SyncShard('channels', {
        'bookmarks/7:100': SyncField(
          value,
          const HybridClock(physicalMs: 1, nodeId: 'remote'),
        ),
      });
      expect(
        SyncShard.decodeGzip('channels', poisoned.encodeGzip()).fields,
        isEmpty,
      );
    }
    final preview = ChannelBookmark(message: clean, createdAt: 1).toJson();
    ((preview['message'] as Map)['linkPreview'] as Map)['thumbUrl'] =
        'http://intranet/secret';
    expect(() => ChannelBookmark.fromJson(preview), throwsFormatException);
    expect(
      const ChannelLinkPreview(
        url: 'https://example.com',
        thumbUrl: 'secret',
      ).sanitizedForStorage().thumbUrl,
      isEmpty,
    );
  });

  test(
    'bookmarks hydrate in bounded batches without persisting refreshed tokens',
    () async {
      final store = await openStore();
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        7,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      final messages = [
        for (var id = 1; id <= 205; id++)
          ChannelMessage(channelId: 7, id: id, media: _message.media),
      ];
      await store.importChannels(
        jsonEncode(
          TelegramStore(
            preferences: {
              7: const ChannelPreference(visibility: ChannelVisibility.vault),
            },
            bookmarks: [
              for (final message in messages)
                ChannelBookmark(
                  message: message.sanitizedForStorage(),
                  createdAt: 1,
                ),
            ],
          ).toJson(),
        ),
      );
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..telegramPages[7] = TelegramMessagesResult(items: messages);
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      await controller.hydrateBookmarks(items: controller.bookmarks);
      expect(
        repository.telegramHydrationRequests.map(
          (request) => request.ids.length,
        ),
        [100, 100, 5],
      );
      expect(
        repository.telegramHydrationRequests.every(
          (request) =>
              request.private && request.accessHash == _channel.accessHash,
        ),
        isTrue,
      );
      final bookmark = controller.bookmarks.first;
      expect(
        controller.hydratedBookmark(bookmark)!.media.single.mediaKey,
        'test-media',
      );
      expect(
        jsonEncode(await store.exportSyncChannels()),
        isNot(contains('test-media')),
      );
      await controller.hydrateBookmarks(items: controller.bookmarks);
      expect(repository.telegramHydrationRequests, hasLength(3));
      store.lockChannelVault();
      expect(controller.hydratedBookmark(bookmark), isNull);
      await store.unlockChannelVault('4826');
      repository.pendingHydration = Completer<List<ChannelMessage>>();
      final pending = controller.hydrateBookmarks(items: controller.bookmarks);
      store.lockChannelVault();
      await store.unlockChannelVault('4826');
      repository.pendingHydration!.complete(messages);
      await pending;
      expect(controller.hydratedBookmark(bookmark), isNull);
      expect(repository.telegramRequests, contains('tgClearMedia'));
    },
  );

  test(
    'vault locking preserves public feeds and hydrated media without repeat revocation',
    () async {
      final store = await openStore();
      await store.setChannelVaultPin('4826');
      await store.saveChannelPreference(
        8,
        const ChannelPreference(visibility: ChannelVisibility.vault),
      );
      const privateMessage = ChannelMessage(channelId: 8, id: 200);
      await store.setChannelBookmark(_message, true);
      await store.setChannelBookmark(privateMessage, true);
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel, const TelegramChannel(channelId: 8)]
        ..telegramPages[7] = const TelegramMessagesResult(items: [_message])
        ..telegramPages[8] = const TelegramMessagesResult(
          items: [privateMessage],
        );
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      await controller.loadMessages(_key(7));
      await controller.loadMessages(_key(8));
      await controller.hydrateBookmarks(items: controller.bookmarks);
      final publicBookmark = controller.bookmarks.firstWhere(
        (bookmark) => bookmark.message.channelId == 7,
      );
      store.lockChannelVault();
      await Future<void>.delayed(Duration.zero);
      expect(controller.feed(_key(7)).items, [_message]);
      expect(controller.hydratedBookmark(publicBookmark), _message);
      expect(repository.telegramMediaRevocations, hasLength(1));
      expect(repository.telegramMediaRevocations.single.privateOnly, isTrue);
      expect(repository.telegramMediaRevocations.single.channelIds, [8]);
      store.lockChannelVault();
      store.lockChannelVault();
      await Future<void>.delayed(Duration.zero);
      expect(repository.telegramMediaRevocations, hasLength(1));
      await store.unlockChannelVault('4826');
      expect(controller.feed(_key(8)).loaded, isFalse);
      expect(controller.feed(_key(7)).loaded, isTrue);
    },
  );

  test('vault lock does not invalidate an in-flight public page', () async {
    final store = await openStore();
    await store.setChannelVaultPin('4826');
    final pending = Completer<TelegramMessagesResult>();
    final repository = _TelegramRepository()
      ..telegramChannels = [_channel]
      ..pending = pending;
    final controller = TelegramController(repository, store);
    addTearDown(controller.dispose);
    await _subscribeChannels(store, repository);
    final load = controller.loadMessages(_key(7));
    store.lockChannelVault();
    pending.complete(const TelegramMessagesResult(items: [_message]));
    await load;
    expect(controller.feed(_key(7)).items, [_message]);
    expect(controller.feed(_key(7)).error, isEmpty);
  });

  test('locking an already locked vault leaves public caches intact', () async {
    final store = await openStore();
    final repository = _TelegramRepository()
      ..telegramChannels = [_channel]
      ..telegramPages[7] = const TelegramMessagesResult(items: [_message]);
    final controller = TelegramController(repository, store);
    addTearDown(controller.dispose);
    await _subscribeChannels(store, repository);
    await controller.loadMessages(_key(7));
    var notifications = 0;
    store.telegramListenable.addListener(() => notifications++);
    store.lockChannelVault();
    store.lockChannelVault();
    expect(notifications, 0);
    await store.setChannelBookmark(_message, true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.feed(_key(7)).items, [_message]);
    expect(repository.telegramMediaRevocations, isEmpty);
  });

  test(
    'vault async unlock and PIN replacement cannot override a later lock',
    () async {
      final files = MemoryFiles();
      final hashing = Completer<String>();
      final hashStarted = Completer<void>();
      var delayHash = false;
      final store = await openStore(const {}, (pin, salt) {
        if (!delayHash) return hashProfilePin(pin, salt);
        hashStarted.complete();
        return hashing.future;
      }, files);
      await store.setChannelVaultPin('4826');
      store.lockChannelVault();
      final unlocking = store.unlockChannelVault('4826');
      final rejectedUnlock = expectLater(unlocking, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      store.lockChannelVault();
      await rejectedUnlock;
      expect(store.channelVaultUnlocked, isFalse);
      await store.unlockChannelVault('4826');
      delayHash = true;
      final replacing = store.setChannelVaultPin('1234');
      final rejectedPin = expectLater(replacing, throwsStateError);
      await hashStarted.future;
      store.lock();
      hashing.complete('a' * 64);
      await rejectedPin;
      expect(store.channelVaultUnlocked, isFalse);
      await store.unlockChannelVault('4826');
    },
  );

  test(
    'queued read cursor merges with the latest preferences and never decreases',
    () async {
      final store = await openStore();
      final repository = FakeRepository()..telegramChannels = [_channel];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      final preferenceWrite = store.saveChannelPreference(
        7,
        const ChannelPreference(
          alias: 'latest',
          muted: true,
          lastReadMessageId: 120,
        ),
      );
      final read = controller.markRead(_channel, 100, remote: false);
      await Future.wait([preferenceWrite, read]);
      expect(store.telegram.preference(7).alias, 'latest');
      expect(store.telegram.preference(7).muted, isTrue);
      expect(store.telegram.preference(7).lastReadMessageId, 120);
      await Future.wait([
        store.updateChannelReadCursor(7, 150),
        store.updateChannelReadCursor(7, 130),
      ]);
      expect(store.telegram.preference(7).lastReadMessageId, 150);
      final viewer = await openStore(viewerPreferences);
      final other = TelegramController(repository, viewer);
      addTearDown(other.dispose);
      await other.markRead(_channel, 200);
      expect(viewer.telegram.preference(7).lastReadMessageId, 200);
      expect(repository.telegramRequests, isNot(contains('tgMarkRead')));
    },
  );

  test(
    'authorization preempts status and cancel invalidates a late successful auth response',
    () async {
      final store = await openStore();
      final repository = _AuthRepository()
        ..pendingStatus = Completer<TelegramAuthStatus>()
        ..pendingAuth = Completer<TelegramAuthStatus>();
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      final status = controller.syncStatus();
      final auth = controller.startQr();
      expect(controller.authorizing, isTrue);
      await controller.cancelAuth();
      expect(controller.authorizing, isFalse);
      repository.pendingAuth!.complete(
        const TelegramAuthStatus(
          state: TelegramAuthState.authorized,
          configured: true,
        ),
      );
      repository.pendingStatus!.complete(
        const TelegramAuthStatus(
          state: TelegramAuthState.qrWaiting,
          configured: true,
        ),
      );
      await Future.wait([status, auth]);
      expect(controller.status.state, TelegramAuthState.loggedOut);
      repository.pendingStatus = null;
      await controller.syncStatus();
      expect(
        repository.telegramRequests.where((request) => request == 'tgStatus'),
        hasLength(2),
      );
      repository.pendingAuth = null;
      await controller.startQr();
      expect(controller.authorizing, isFalse);
    },
  );

  test(
    'logout reconciles a local success after a remote failure and releases authorization',
    () async {
      final store = await openStore();
      final repository = _AuthRepository()
        ..telegramChannels = [_channel]
        ..failLogout = true;
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      await controller.logout();
      expect(controller.status.state, TelegramAuthState.loggedOut);
      expect(controller.channels, isEmpty);
      expect(controller.authorizing, isFalse);
      expect(controller.error, isEmpty);
      expect(repository.telegramRequests, contains('tgStatus'));
    },
  );

  test(
    'incognito transitions clear feeds translations hydrated bookmarks and pending responses',
    () async {
      final store = await openStore();
      await store.setChannelBookmark(_message, true);
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..telegramPages[7] = const TelegramMessagesResult(items: [_message]);
      final translation = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => true,
        translateText: (_) async => 'translated',
      );
      final controller = TelegramController(
        repository,
        store,
        translation: translation,
      );
      addTearDown(controller.dispose);
      addTearDown(() => translation.sync(false));
      await _subscribeChannels(store, repository);
      await controller.loadMessages(_key(7));
      await controller.hydrateBookmarks(items: controller.bookmarks);
      expect(await controller.translate(_message), 'translated');
      final bookmark = controller.bookmarks.single;
      for (final mode in ['all', 'off']) {
        await store.setIncognitoBrowse(mode);
        expect(controller.feed(_key(7)).items, isEmpty);
        expect(controller.translated(_message), isNull);
        expect(controller.hydratedBookmark(bookmark), isNull);
        await controller.loadMessages(_key(7));
        await controller.hydrateBookmarks(items: controller.bookmarks);
        expect(await controller.translate(_message), 'translated');
      }
      repository.pending = Completer<TelegramMessagesResult>();
      final pending = controller.loadMessages(_key(7), refresh: true);
      await store.setIncognitoBrowse('all');
      repository.pending!.complete(
        const TelegramMessagesResult(items: [_message]),
      );
      await pending;
      expect(controller.feed(_key(7)).items, isEmpty);
      expect(
        repository.telegramRequests
            .where((request) => request == 'tgClearMedia')
            .length,
        greaterThanOrEqualTo(3),
      );
    },
  );

  test(
    'account directory loads on demand, cancels and refreshes channel snapshots once',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..snapshots = [
          _channel.copyWith(
            title: 'Fresh title',
            avatarUrl: 'http://127.0.0.1/tg/avatar',
          ),
        ];
      final controller = TelegramController(repository, store)
        ..status = const TelegramAuthStatus(
          state: TelegramAuthState.authorized,
          configured: true,
        );
      addTearDown(controller.dispose);
      controller.setTabActive(true);

      final result = await controller.loadAccountChannels();
      expect(result.items.single.channelId, 7);
      expect(repository.directoryCursors, [null]);
      await controller.subscribe(_channel);
      await controller.refreshChannelSnapshots();
      await controller.refreshChannelSnapshots();
      expect(controller.channel(7)?.title, 'Fresh title');
      expect(controller.channel(7)?.avatarUrl, 'http://127.0.0.1/tg/avatar');
      expect(repository.snapshotRequests, [
        [7],
      ]);

      repository.pendingDialogs = Completer<TelegramDialogsResult>();
      final pending = controller.loadAccountChannels();
      await Future<void>.delayed(Duration.zero);
      controller.cancelDirectoryReads();
      repository.pendingDialogs!.complete(const TelegramDialogsResult());
      await expectLater(pending, throwsStateError);
      expect(repository.canceledReads, contains(TelegramReadScope.directory));
    },
  );

  test(
    'refreshing channel messages updates the in-memory latest cursor',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramPages[7] = const TelegramMessagesResult(
          items: [ChannelMessage(id: 101, channelId: 7, date: 234)],
        );
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await controller.subscribe(_channel);
      await controller.loadMessages(_key(7), refresh: true);
      expect(controller.channel(7)?.topMessageId, 101);
      expect(controller.channel(7)?.lastMessageDate, 234);
    },
  );

  test(
    'local subscriptions never join leave or import account dialogs',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()..telegramChannels = [_channel];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      expect(controller.channels, isEmpty);
      await controller.subscribe(_channel);
      expect(controller.channels.single.channelId, 7);
      repository.failMessages = true;
      await controller.loadMessages(_key(7));
      expect(controller.feed(_key(7)).error, contains('messages unavailable'));
      await controller.unsubscribe(_channel);
      expect(controller.channels, isEmpty);
      expect(controller.feed(_key(7)).items, isEmpty);
      expect(store.telegram.preference(7).subscription, isNull);
      expect(repository.telegramRequests, isNot(contains('tgJoinChannel')));
      expect(repository.telegramRequests, isNot(contains('tgLeaveChannel')));
      expect(repository.directoryCursors, isEmpty);
    },
  );

  test(
    'authorized startup does not import existing account subscriptions',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..telegramStatus = const TelegramAuthStatus(
          state: TelegramAuthState.authorized,
          configured: true,
        );
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      controller.setTabActive(true);
      controller.start();
      await Future<void>.delayed(Duration.zero);
      expect(controller.status.state, TelegramAuthState.authorized);
      expect(controller.channels, isEmpty);
      expect(repository.directoryCursors, isEmpty);
      expect(repository.messageRequests, isEmpty);
    },
  );

  test(
    'subscriptions survive restart backup and WebDAV without runtime URLs',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository();
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      final channel = TelegramChannel.fromJson({
        ..._channel.toJson(),
        'avatarUrl': 'http://127.0.0.1/tg/runtime',
      });
      await controller.subscribe(channel);
      final restarted = await restartStore(store);
      final restored = TelegramController(repository, restarted);
      addTearDown(restored.dispose);
      expect(restored.channels.single.channelId, 7);
      expect(restored.channels.single.accessHash, _channel.accessHash);
      expect(restored.channels.single.avatarUrl, isEmpty);
      final backup = await store.exportChannels();
      expect(backup, isNot(contains('/tg/runtime')));
      expect(
        TelegramStore.fromJson(
          jsonDecode(backup) as Map<String, dynamic>,
        ).preference(7).subscription!.channelId,
        7,
      );
      final shard = createTelegramSyncShard(store.telegram, 'local');
      final synced = telegramStoreFromShard(
        SyncShard.decodeGzip('channels', shard.encodeGzip()),
      );
      expect(synced.preference(7).subscription!.channelId, 7);
      expect(repository.directoryCursors, isEmpty);
    },
  );

  test(
    'unsubscribing preserves channel preferences and saved messages',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository();
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await controller.subscribe(_channel);
      await store.updateChannelPreference(
        7,
        (value) => value.copyWith(alias: '别名', pinned: true),
      );
      await store.setChannelBookmark(_message, true);
      await controller.unsubscribe(_channel);
      expect(store.telegram.preference(7).alias, '别名');
      expect(store.telegram.preference(7).pinned, isTrue);
      expect(store.telegram.bookmarks, hasLength(1));
      await expectLater(
        controller.subscribe(const TelegramChannel()),
        throwsStateError,
      );
      expect(repository.telegramRequests, isEmpty);
    },
  );

  test('stored subscription rejects mismatched IDs and runtime URLs', () {
    final preference = ChannelPreference(subscription: _channel).toJson();
    final mismatched = const TelegramStore().toJson()
      ..['preferences'] = {'8': preference};
    expect(() => TelegramStore.fromJson(mismatched), throwsFormatException);
    final shard = SyncShard('channels', {
      'preferences/8': SyncField(
        preference,
        const HybridClock(physicalMs: 1, nodeId: 'remote'),
      ),
    });
    expect(
      SyncShard.decodeGzip('channels', shard.encodeGzip()).fields,
      isEmpty,
    );
    (preference['subscription'] as Map)['avatarUrl'] =
        'http://127.0.0.1/tg/token';
    expect(() => ChannelPreference.fromJson(preference), throwsFormatException);
  });

  test(
    'switching channels cancels history without rebuilding the directory',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel, const TelegramChannel(channelId: 8)];
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      var directoryChanges = 0;
      controller.addListener(() => directoryChanges++);
      final first = Completer<TelegramMessagesResult>();
      repository.pending = first;
      final oldLoad = controller.loadMessages(_key(7));
      final second = Completer<TelegramMessagesResult>();
      repository.pending = second;
      final currentLoad = controller.loadMessages(_key(8));
      expect(repository.canceledReads, contains(TelegramReadScope.history));
      second.complete(
        const TelegramMessagesResult(
          items: [ChannelMessage(channelId: 8, id: 9)],
        ),
      );
      await currentLoad;
      first.complete(const TelegramMessagesResult(items: [_message]));
      await oldLoad;
      expect(controller.feed(_key(7)).items, isEmpty);
      expect(controller.feed(_key(8)).items.single.id, 9);
      expect(directoryChanges, 0);
    },
  );

  test(
    'bookmark hydration requests only displayed entries and ignores canceled responses',
    () async {
      final store = await openStore();
      final messages = [
        for (var id = 1; id <= 40; id++) ChannelMessage(channelId: 7, id: id),
      ];
      await store.importChannels(
        jsonEncode(
          TelegramStore(
            bookmarks: [
              for (final message in messages)
                ChannelBookmark(message: message, createdAt: 1),
            ],
          ).toJson(),
        ),
      );
      final pending = Completer<List<ChannelMessage>>();
      final repository = _TelegramRepository()
        ..telegramChannels = [_channel]
        ..telegramPages[7] = TelegramMessagesResult(items: messages)
        ..pendingHydration = pending;
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      final load = controller.hydrateBookmarks(
        items: controller.bookmarks.take(20),
      );
      expect(repository.telegramHydrationRequests.single.ids, hasLength(20));
      controller.cancelBookmarks();
      pending.complete(messages.take(20).toList());
      await load;
      expect(controller.hydratedBookmark(controller.bookmarks.first), isNull);
      repository.pendingHydration = null;
      await controller.hydrateBookmarks(items: controller.bookmarks.take(20));
      expect(repository.telegramHydrationRequests, hasLength(2));
      expect(
        controller.hydratedBookmark(controller.bookmarks.first),
        isNotNull,
      );
      expect(controller.hydratedBookmark(controller.bookmarks.last), isNull);
    },
  );

  test(
    'bookmark hydration runs two channels at a time and respects removals',
    () async {
      final store = await openStore();
      final messages = [
        for (final channelId in [7, 8, 9])
          ChannelMessage(channelId: channelId, id: 100),
      ];
      final bookmarks = [
        for (final message in messages)
          ChannelBookmark(message: message, createdAt: 1),
      ];
      await store.importChannels(
        jsonEncode(TelegramStore(bookmarks: bookmarks).toJson()),
      );
      final repository = _TelegramRepository()
        ..telegramChannels = [
          for (final message in messages)
            TelegramChannel(channelId: message.channelId),
        ];
      for (final message in messages) {
        repository.pendingHydrations[message.channelId] =
            Completer<List<ChannelMessage>>();
      }
      final controller = TelegramController(repository, store);
      addTearDown(controller.dispose);
      await _subscribeChannels(store, repository);
      final load = controller.hydrateBookmarks(items: bookmarks);
      expect(
        repository.telegramHydrationRequests.map(
          (request) => request.channelId,
        ),
        [7, 8],
      );
      repository.pendingHydrations[8]!.complete([messages[1]]);
      await Future<void>.delayed(Duration.zero);
      expect(
        repository.telegramHydrationRequests.map(
          (request) => request.channelId,
        ),
        [7, 8, 9],
      );
      expect(controller.hydratedBookmark(bookmarks[1]), isNotNull);
      await store.setChannelBookmark(messages[0], false);
      expect(controller.isBookmarked(messages[0]), isFalse);
      repository.pendingHydrations[7]!.complete([messages[0]]);
      repository.pendingHydrations[9]!.complete([messages[2]]);
      await load;
      expect(controller.hydratedBookmark(bookmarks[0]), isNull);
      expect(controller.hydratedBookmark(bookmarks[2]), isNotNull);
      expect(controller.isBookmarked(messages[2]), isTrue);
      expect(controller.bookmarkError, isEmpty);
    },
  );

  test('pending read cursors flush even after locking the profile', () async {
    final store = await openStore();
    await store.saveProfile(
      id: 'default',
      name: 'Admin',
      sources: const [],
      download: true,
      pin: '123456',
    );
    await store.saveChannelPreference(
      7,
      const ChannelPreference(subscription: _channel),
    );
    await store.updateChannelReadCursor(7, 88);
    store.lock();
    await store.flushPendingWrites();
    final restarted = await restartStore(store);
    await restarted.switchProfile('default', pin: '123456');
    expect(restarted.telegram.preference(7).lastReadMessageId, 88);
  });

  test(
    'locking vault or toggling incognito clears revoked avatars for refresh',
    () async {
      final store = await openStore();
      await store.setChannelVaultPin('4826');
      final repository = _TelegramRepository()
        ..snapshots = [
          _channel.copyWith(avatarUrl: 'http://127.0.0.1/tg/avatar-1'),
        ];
      final controller = TelegramController(repository, store)
        ..status = const TelegramAuthStatus(
          state: TelegramAuthState.authorized,
          configured: true,
        );
      addTearDown(controller.dispose);
      controller.setTabActive(true);
      await controller.subscribe(_channel);
      await controller.refreshChannelSnapshots();
      expect(controller.channel(7)?.avatarUrl, 'http://127.0.0.1/tg/avatar-1');

      store.lockChannelVault();
      expect(controller.channel(7)?.avatarUrl, isEmpty);
      expect(controller.hasPendingChannelSnapshots(), isTrue);
      repository.snapshots = [
        _channel.copyWith(avatarUrl: 'http://127.0.0.1/tg/avatar-2'),
      ];
      await controller.refreshChannelSnapshots();
      expect(controller.channel(7)?.avatarUrl, 'http://127.0.0.1/tg/avatar-2');

      await store.setIncognitoBrowse('all');
      expect(controller.channel(7)?.avatarUrl, isEmpty);
      expect(controller.hasPendingChannelSnapshots(), isTrue);
    },
  );

  test(
    'snapshots skip missing accessHash and filtered loads preserve top cursor',
    () async {
      final store = await openStore();
      final repository = _TelegramRepository()
        ..snapshots = [
          _channel.copyWith(avatarUrl: 'http://127.0.0.1/tg/avatar'),
        ]
        ..telegramPages[7] = const TelegramMessagesResult(
          items: [ChannelMessage(id: 50, channelId: 7, date: 100)],
        );
      final controller = TelegramController(repository, store)
        ..status = const TelegramAuthStatus(
          state: TelegramAuthState.authorized,
          configured: true,
        );
      addTearDown(controller.dispose);
      controller.setTabActive(true);
      await controller.subscribe(_channel);
      await controller.subscribe(
        const TelegramChannel(channelId: 8, title: 'NoHash'),
      );
      await controller.refreshChannelSnapshots();
      expect(repository.snapshotRequests, [
        [7],
      ]);
      await controller.loadMessages((
        channelId: 7,
        query: 'filter',
        filter: TelegramMediaFilter.all,
        hashtag: '',
      ), refresh: true);
      expect(controller.channel(7)?.topMessageId, _channel.topMessageId);
    },
  );

  test(
    'disposing or unsubscribing during in-flight loadMessages does not throw',
    () async {
      final store = await openStore();
      final pending = Completer<TelegramMessagesResult>();
      final repository = _TelegramRepository()..pending = pending;
      final controller = TelegramController(repository, store);
      await controller.subscribe(_channel);
      final load = controller.loadMessages(_key(7), refresh: true);
      controller.dispose();
      pending.complete(
        const TelegramMessagesResult(
          items: [ChannelMessage(id: 99, channelId: 7, date: 500)],
        ),
      );
      await load;

      final pending2 = Completer<TelegramMessagesResult>();
      final repository2 = _TelegramRepository()..pending = pending2;
      final controller2 = TelegramController(repository2, store);
      addTearDown(controller2.dispose);
      final load2 = controller2.loadMessages(_key(7), refresh: true);
      await store.updateChannelPreference(
        7,
        (preference) => preference.copyWith(clearSubscription: true),
      );
      pending2.complete(
        const TelegramMessagesResult(
          items: [ChannelMessage(id: 99, channelId: 7, date: 500)],
        ),
      );
      await load2;
      expect(controller2.channel(7), isNull);
      expect(controller2.feed(_key(7)).items, isEmpty);
    },
  );
}
