import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/telegram_models.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

Drama drama(
  String key, {
  String source = 'hongguo',
  String? title,
  String category = '',
  int episodes = 80,
}) => Drama(
  id: '$source:$key',
  source: source,
  title: title ?? key,
  category: category,
  episodes: episodes,
);

WatchEntry watching(Drama drama, {int episode = 1, double position = 10}) =>
    WatchEntry(
      drama: drama,
      episode: episode,
      position: position,
      duration: 100,
      updatedAt: DateTime(2026, 10, 20),
    );

final viewerPreferences = <String, Object>{
  'profiles': jsonEncode([
    LocalProfile(
      id: 'default',
      name: '管理员',
      admin: true,
      salt: '0' * 32,
      pinHash: '1' * 64,
    ).toJson(),
    const LocalProfile(
      id: 'viewer',
      name: '访客',
      sources: ['hongguo'],
      download: false,
    ).toJson(),
  ]),
  'activeProfile': 'viewer',
};

LocalFiles temporaryFiles() {
  final directory = Directory.systemTemp.createTempSync('local-store-');
  addTearDown(
    () => directory.delete(recursive: true).catchError((Object _) => directory),
  );
  return LocalFiles(Directory(path.join(directory.path, 'store')));
}

class MemoryFiles extends LocalFiles {
  MemoryFiles() : super(Directory('memory'));
  final contents = <String, String>{};

  @override
  Future<bool> exists() async => contents.containsKey(LocalFiles.marker);

  @override
  Future<Object?> read(String name, {void Function()? onFallback}) async =>
      contents[name] == null ? null : jsonDecode(contents[name]!);

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) async =>
      contents[name] = jsonEncode(value);

  @override
  Future<void> writeBatch(Map<String, Object?> files) async => contents.addAll({
    for (final entry in files.entries) entry.key: jsonEncode(entry.value),
  });

  @override
  Future<void> replaceAll(Map<String, Object?> files) async => contents
    ..clear()
    ..addAll({
      for (final entry in files.entries) entry.key: jsonEncode(entry.value),
    });

  @override
  Future<void> remove(String directory) async =>
      contents.removeWhere((name, _) => name.startsWith('$directory/'));

  @override
  Future<void> quarantine(String name) async => contents.remove(name);

  @override
  Future<Map<String, String>> dump() async => Map.of(contents);
}

Future<LocalStore> openStore([
  Map<String, Object> initial = const {},
  Future<String> Function(String pin, String salt)? pinHasher,
  LocalFiles? files,
]) async {
  SharedPreferences.setMockInitialValues(Map.of(initial));
  final store = await LocalStore.open(
    await SharedPreferences.getInstance(),
    files ?? MemoryFiles(),
    pinHasher: pinHasher,
  );
  addTearDown(store.dispose);
  return store;
}

DownloadJob downloadJob(
  Drama drama,
  int episode, {
  String state = 'completed',
  double progress = 1,
  int bytes = 0,
  int created = 0,
  int revision = 0,
  bool danmakuCached = false,
  int danmakuCount = 0,
}) => DownloadJob(
  id: '${drama.id}:$episode',
  drama: drama,
  episode: Episode(const {}, episode),
  state: state,
  progress: progress,
  bytes: bytes,
  created: created,
  revision: revision,
  danmakuCached: danmakuCached,
  danmakuCount: danmakuCount,
);

DramaDetail dramaDetail(
  Drama drama, {
  int count = 80,
  Set<int> vip = const {},
  String warning = '',
}) => DramaDetail(drama, [
  for (var number = 1; number <= count; number++)
    Episode({'currentEpisode': number, 'vip': vip.contains(number)}, number),
], warning: warning);

Future<LocalStore> restartStore(LocalStore store) async {
  final restarted = await LocalStore.open(store.preferences, store.files);
  addTearDown(restarted.dispose);
  return restarted;
}

class FakeRepository extends AppRepository {
  TelegramAuthStatus telegramStatus = const TelegramAuthStatus();
  List<TelegramChannel> telegramChannels = const [];
  final telegramPages = <int, TelegramMessagesResult>{};
  final telegramRequests = <String>[];
  final telegramMediaRevocations =
      <({bool privateOnly, List<int> channelIds})>[];
  TelegramResolvedChannel telegramResolved = const TelegramResolvedChannel();
  TelegramJoinResult telegramJoin = const TelegramJoinResult(
    joined: true,
    requestPending: false,
    channelId: 7,
    channel: TelegramChannel(channelId: 7),
  );
  final telegramHydrationRequests =
      <({int channelId, int accessHash, List<int> ids, bool private})>[];

  @override
  Future<TelegramAuthStatus> tgStatus() async {
    telegramRequests.add('tgStatus');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgSaveCredentials({
    required int apiId,
    required String apiHash,
    bool clear = false,
  }) async {
    telegramRequests.add('tgSaveCredentials');
    return telegramStatus = TelegramAuthStatus(
      state: clear
          ? TelegramAuthState.unconfigured
          : TelegramAuthState.loggedOut,
      configured: !clear,
    );
  }

  @override
  Future<TelegramConnectionResult> tgTestConnection() async {
    telegramRequests.add('tgTestConnection');
    return const TelegramConnectionResult(connected: true, latencyMs: 1);
  }

  @override
  Future<TelegramAuthStatus> tgAuthStartQr() async {
    telegramRequests.add('tgAuthStartQr');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgAuthSendCode(String phone) async {
    telegramRequests.add('tgAuthSendCode');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgAuthVerifyCode(String code) async {
    telegramRequests.add('tgAuthVerifyCode');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgAuthVerifyPassword(String password) async {
    telegramRequests.add('tgAuthVerifyPassword');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgAuthCancel() async {
    telegramRequests.add('tgAuthCancel');
    return telegramStatus;
  }

  @override
  Future<TelegramAuthStatus> tgAuthLogout() async {
    telegramRequests.add('tgAuthLogout');
    return telegramStatus;
  }

  @override
  Future<TelegramDialogsResult> tgDialogs({
    int limit = 40,
    TelegramDialogCursor? cursor,
  }) async {
    telegramRequests.add('tgDialogs');
    return TelegramDialogsResult(items: telegramChannels);
  }

  @override
  Future<TelegramResolvedChannel> tgResolveChannel(
    String target, {
    bool private = false,
  }) async {
    telegramRequests.add('tgResolveChannel');
    return telegramResolved;
  }

  @override
  Future<TelegramJoinResult> tgJoinChannel(String target) async {
    telegramRequests.add('tgJoinChannel');
    return telegramJoin;
  }

  @override
  Future<void> tgLeaveChannel(int channelId, {int accessHash = 0}) async {
    telegramRequests.add('tgLeaveChannel');
  }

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
  }) async {
    telegramRequests.add('tgMessages');
    return telegramPages[channelId] ?? const TelegramMessagesResult();
  }

  @override
  Future<void> tgMarkRead(
    int channelId,
    int messageId, {
    int accessHash = 0,
  }) async {
    telegramRequests.add('tgMarkRead');
  }

  @override
  Future<TelegramSavedMedia> tgSaveMedia(
    String mediaKey, {
    String file = '',
    bool private = false,
  }) async {
    telegramRequests.add('tgSaveMedia');
    return TelegramSavedMedia(
      file: file.isEmpty ? '/downloads/telegram.bin' : file,
      bytes: 0,
    );
  }

  @override
  Future<List<ChannelMessage>> tgMessagesByIds(
    int channelId,
    List<int> messageIds, {
    int accessHash = 0,
    bool private = false,
  }) async {
    telegramRequests.add('tgMessagesByIds');
    telegramHydrationRequests.add((
      channelId: channelId,
      accessHash: accessHash,
      ids: List.of(messageIds),
      private: private,
    ));
    return [
      for (final message
          in telegramPages[channelId]?.items ?? const <ChannelMessage>[])
        if (messageIds.contains(message.id) ||
            message.messageIds.any(messageIds.contains))
          message,
    ];
  }

  @override
  Future<void> tgClearMedia({
    bool privateOnly = false,
    List<int> channelIds = const [],
  }) async {
    telegramRequests.add('tgClearMedia');
    telegramMediaRevocations.add((
      privateOnly: privateOnly,
      channelIds: List.of(channelIds),
    ));
  }

  List<CatalogCategory> categoryList = const [
    CatalogCategory.all,
    CatalogCategory('short_play', '真人剧'),
  ];
  List<Drama> recommended = [
    drama('r1', title: '推荐剧一'),
    drama('r2', title: '推荐剧二'),
    drama('r3', title: '推荐剧三'),
  ];
  List<String> suggestionList = const [];
  List<RankingBoard> boardList = const [];
  final cachedPages = <String, CatalogPage>{};
  final catalogRequests = <String>[];
  final catalogLanes = <String>[];
  final rankingRequests = <String>[];
  final recommendRequests = <({bool more, bool force})>[];
  final cachedRecommendationRequests = <({String source, String genre})>[];
  final cachedRecommendationPages = <String, CatalogPage>{};
  final catalogPrefetchCancels = <({String keepSource, String keepLane})>[];
  final detailForces = <bool>[];
  final seasonForces = <bool>[];
  final detailOrder = <String>[];
  int detailCancels = 0;
  final detailCancelScopes = <String>[];
  final seasonScopes = <String>[];
  String failure = '';
  List<DownloadJob>? jobs;
  int downloadRequests = 0;
  ResourceSettings resource = const ResourceSettings();
  final savedResources = <ResourceSettings>[];

  @override
  Future<ResourceSettings> resourceSettings() async => resource;

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    savedResources.add(settings);
    return resource = settings;
  }

  @override
  bool get supportsDownloads => jobs != null;

  @override
  Future<List<DownloadJob>> downloads() async {
    downloadRequests++;
    return jobs ?? const [];
  }

  final enqueued = <({String drama, List<int> episodes, int quality})>[];
  final controls = <String>[];
  final failingControls = <String>{};

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    enqueued.add((
      drama: detail.drama.id,
      episodes: [for (final episode in episodes) episode.number],
      quality: quality,
    ));
    return episodes.length;
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    if (failingControls.contains(id)) throw AppFailure('无法处理 $id');
    controls.add('$command|$id');
  }

  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage([
        query.isEmpty
            ? drama('$category-$page', source: source, title: '分类$category')
            : drama('found', source: source, title: '搜到的剧'),
      ], page: page);

  @override
  Future<void> initialize() async {}

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => categoryList;

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    recommendRequests.add((more: more, force: force));
    return CatalogPage(recommended);
  }

  @override
  Future<CatalogPage> cachedRecommendations(String source, String genre) async {
    cachedRecommendationRequests.add((source: source, genre: genre));
    return cachedRecommendationPages['$source|$genre'] ?? CatalogPage(const []);
  }

  @override
  Future<void> cancelCatalogPrefetch({
    String keepSource = '',
    String keepLane = '',
  }) async {
    catalogPrefetchCancels.add((keepSource: keepSource, keepLane: keepLane));
  }

  @override
  Future<List<RankingBoard>> rankingBoards() async => boardList;

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    rankingRequests.add('${board.id}|$page${force ? '!' : ''}');
    return RankingPage(
      items: [
        for (var rank = page * 2 - 1; rank <= page * 2; rank++)
          RankingItem(
            rank,
            drama('${board.id}-$rank', title: '${board.id}第$rank名'),
          ),
      ],
      page: page,
      hasMore: page < 2,
    );
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String searchScope = '',
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
    String lane = '',
    bool force = false,
    Duration? timeout,
  }) async {
    catalogLanes.add(lane);
    catalogRequests.add('$source|$category|$query|$page${force ? '!' : ''}');
    if (failure.isNotEmpty) throw AppFailure(failure);
    return pageFor(source, category, query, page);
  }

  @override
  Future<CatalogPage> cached(
    String source, {
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
  }) async => cachedPages['$source|$category'] ?? CatalogPage(const []);

  @override
  Future<List<String>> suggestions(
    String source,
    String query, {
    String scope = '',
  }) async => suggestionList;

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) async =>
      throw AppFailure('测试数据没有海报');

  final details = <String, DramaDetail>{};
  final seasonLists = <String, List<DramaSeason>>{};
  String detailFailure = '';
  String seasonFailure = '';
  int detailRequests = 0;
  int seasonRequests = 0;

  @override
  Future<DramaDetail> detail(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async {
    detailRequests++;
    detailForces.add(force);
    detailOrder.add('detail');
    if (detailFailure.isNotEmpty) throw AppFailure(detailFailure);
    return details[drama.id] ?? DramaDetail(drama, const []);
  }

  @override
  Future<List<DramaSeason>> seasons(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async {
    seasonRequests++;
    seasonScopes.add(scope);
    seasonForces.add(force);
    detailOrder.add('seasons');
    if (seasonFailure.isNotEmpty) throw AppFailure(seasonFailure);
    return seasonLists[drama.id] ?? const [];
  }

  @override
  Future<void> cancelDetail({String scope = ''}) async {
    detailCancels++;
    detailCancelScopes.add(scope);
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => throw UnimplementedError();

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      throw UnimplementedError();

  @override
  Future<void> cancelPlayback() async {}

  @override
  Future<void> release(String session) async {}
}
