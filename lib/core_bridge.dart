import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'app_language.dart';
import 'app_device.dart';
import 'models.dart';
import 'danmaku_models.dart';
import 'background_downloads.dart';
import 'local_store.dart';
import 'ranking_models.dart';
import 'cover_decoder.dart';
import 'catalog_updates.dart';
import 'download_collections.dart';
import 'resource_settings.dart';
import 'diary_service.dart';
import 'source_account.dart';
import 'source_health.dart';
import 'slider_captcha_solver.dart';
import 'source_modules.dart';
import 'local_store_persistence.dart';
import 'telegram_models.dart';
import 'webdav_sync_data.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NativeFree = Void Function(Pointer<Utf8>);
typedef _DartFree = void Function(Pointer<Utf8>);
typedef _NativeSymbols = ({
  DynamicLibrary library,
  _DartRequest request,
  _DartFree free,
});

_NativeSymbols? _nativeSymbols;

DynamicLibrary _openNativeLibrary() {
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libduanju_core.so');
  }
  if (Platform.isLinux) {
    final bundled = path.join(
      path.dirname(Platform.resolvedExecutable),
      'lib',
      'libduanju_core.so',
    );
    return DynamicLibrary.open(
      File(bundled).existsSync() ? bundled : 'libduanju_core.so',
    );
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open(
      path.join(path.dirname(Platform.resolvedExecutable), 'duanju_core.dll'),
    );
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return DynamicLibrary.process();
  }
  throw UnsupportedError(tr('当前支持 Android、iOS、Windows、macOS 和 Linux'));
}

_NativeSymbols _resolveNativeSymbols() {
  final cached = _nativeSymbols;
  if (cached != null) return cached;
  final library = _openNativeLibrary();
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'DuanjuRequest',
  );
  final free = library.lookupFunction<_NativeFree, _DartFree>('DuanjuFree');
  return _nativeSymbols = (library: library, request: request, free: free);
}

String _nativeRequest(String body) {
  final symbols = _resolveNativeSymbols();
  final input = body.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = symbols.request(input);
    if (output == nullptr) {
      throw StateError(tr('本地核心没有返回结果'));
    }
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) {
      symbols.free(output);
    }
  }
}

abstract interface class NativeWorker {
  Future<Map<String, dynamic>> request(Object body);

  void close();
}

class NativeWorkerPool {
  NativeWorkerPool({required int maxActive, required this.spawn})
    : _maxActive = maxActive {
    if (maxActive < 1) throw ArgumentError.value(maxActive, 'maxActive');
  }

  final int _maxActive;
  final Future<NativeWorker> Function() spawn;
  final Queue<_QueuedNativeRequest> _queued = Queue<_QueuedNativeRequest>();
  final Queue<NativeWorker> _idle = Queue<NativeWorker>();
  int _active = 0;

  int get activeWorkerCount => _active;
  int get queuedRequestCount => _queued.length;

  Future<Map<String, dynamic>> request(Object body) {
    final completer = Completer<Map<String, dynamic>>();
    _queued.add(_QueuedNativeRequest(body, completer));
    _pump();
    return completer.future;
  }

  void _pump() {
    while (_queued.isNotEmpty && _idle.isNotEmpty) {
      _dispatch(_idle.removeLast(), _queued.removeFirst());
    }
    while (_queued.isNotEmpty && _active < _maxActive) {
      final request = _queued.removeFirst();
      _active++;
      unawaited(_spawnWorker(request));
    }
  }

  Future<void> _spawnWorker(_QueuedNativeRequest request) async {
    try {
      _dispatch(await spawn(), request);
    } catch (error, stack) {
      _active--;
      request.completer.completeError(error, stack);
      _pump();
    }
  }

  void _dispatch(NativeWorker worker, _QueuedNativeRequest request) {
    unawaited(_run(worker, request));
  }

  Future<void> _run(NativeWorker worker, _QueuedNativeRequest request) async {
    try {
      request.completer.complete(await worker.request(request.body));
    } catch (error, stack) {
      request.completer.completeError(error, stack);
    }
    if (_queued.isNotEmpty) {
      _dispatch(worker, _queued.removeFirst());
    } else {
      _idle.add(worker);
      _pump();
    }
  }
}

class _QueuedNativeRequest {
  const _QueuedNativeRequest(this.body, this.completer);

  final Object body;
  final Completer<Map<String, dynamic>> completer;
}

abstract final class _NativeWorkers {
  static const _fastActions = {
    'store',
    'cancelRead',
    'cancelPlayback',
    'release',
    'playbackActivity',
    'cached',
    'cachedRecommendations',
    'flushCatalog',
    'tgAuthCancel',
    'tgClearMedia',
    'tgCancelSaves',
    'tgPrefetchMedia',
  };
  static final _fastPool = NativeWorkerPool(maxActive: 2, spawn: _spawn);
  static final _normalPool = NativeWorkerPool(maxActive: 6, spawn: _spawn);
  static final _telegramPool = NativeWorkerPool(maxActive: 2, spawn: _spawn);
  static final _telegramSavePool = NativeWorkerPool(
    maxActive: 1,
    spawn: _spawn,
  );

  static Future<Map<String, dynamic>> request(Map<String, dynamic> input) {
    final action = input['action'] as String;
    final pool = action == 'tgSaveMedia'
        ? _telegramSavePool
        : action.startsWith('tg') && !_fastActions.contains(action)
        ? _telegramPool
        : _fastActions.contains(action)
        ? _fastPool
        : _normalPool;
    return pool.request(input);
  }

  static Future<NativeWorker> _spawn() async {
    final ready = ReceivePort();
    try {
      await Isolate.spawn(_serve, ready.sendPort);
      final worker = await ready.first as SendPort;
      return _IsolateNativeWorker(worker);
    } finally {
      ready.close();
    }
  }

  static void _serve(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) {
      if (message == null) return requests.close();
      final (input, reply) = message as (Object, SendPort);
      try {
        final body = input is String ? input : jsonEncode(input);
        final result = jsonDecode(_nativeRequest(body)) as Map<String, dynamic>;
        final data = result['data'];
        if (data is Map) {
          final encoded = data['bytes'];
          if (encoded is String && encoded.isNotEmpty) {
            data['bytes'] = TransferableTypedData.fromList([
              base64Decode(encoded),
            ]);
          }
        }
        reply.send((result, null, null));
      } catch (error, stack) {
        try {
          reply.send((null, error, stack));
        } catch (_) {
          reply.send((null, RemoteError('$error', '$stack'), stack));
        }
      }
    });
  }
}

class _IsolateNativeWorker implements NativeWorker {
  const _IsolateNativeWorker(this._port);

  final SendPort _port;

  @override
  Future<Map<String, dynamic>> request(Object body) async {
    final reply = ReceivePort();
    _port.send((body, reply.sendPort));
    try {
      final (result, error, stack) =
          await reply.first as (Map<String, dynamic>?, Object?, StackTrace?);
      if (error != null) {
        Error.throwWithStackTrace(error, stack ?? StackTrace.current);
      }
      return result!;
    } finally {
      reply.close();
    }
  }

  @override
  void close() => _port.send(null);
}

Uint8List? decodeNativeBytes(Object? value) => switch (value) {
  final TransferableTypedData data => data.materialize().asUint8List(),
  final String encoded when encoded.isNotEmpty => base64Decode(encoded),
  _ => null,
};

enum TelegramReadScope { directory, history, bookmarks }

class AppFailure implements Exception {
  AppFailure(this.message, {this.code = '', this.retryAt});

  factory AppFailure.fromNative(Map<String, dynamic> response) {
    final retryAt = response['retryAt'];
    final code = response['code'] as String? ?? '';
    return AppFailure(
      trNativeError(response['error'] as String? ?? '读取失败，请重试'),
      code: code,
      retryAt: retryAt is String ? DateTime.tryParse(retryAt) : null,
    );
  }

  final DateTime? retryAt;
  final String message;
  final String code;
  @override
  String toString() => message;
}

class CoverAsset {
  const CoverAsset.file(this.path, {this.revision}) : bytes = null;
  const CoverAsset.memory(this.bytes, {this.revision}) : path = null;
  final String? path;
  final Uint8List? bytes;
  final Object? revision;
}

abstract class AppRepository {
  Future<TelegramAuthStatus> tgStatus() async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgSaveCredentials({
    required int apiId,
    required String apiHash,
    bool clear = false,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<TelegramConnectionResult> tgTestConnection() async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthStartQr() async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthSendCode(String phone) async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthVerifyCode(String code) async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthVerifyPassword(String password) async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthCancel() async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramAuthStatus> tgAuthLogout() async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramDialogsResult> tgDialogs({
    int limit = 40,
    TelegramDialogCursor? cursor,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<List<TelegramChannel>> tgChannelSnapshots(
    List<TelegramChannel> channels,
  ) async => throw UnsupportedError('Telegram is unavailable');

  Future<void> cancelTelegramReads({TelegramReadScope? scope}) async {}

  Future<TelegramResolvedChannel> tgResolveChannel(
    String target, {
    bool private = false,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<TelegramJoinResult> tgJoinChannel(String target) async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<void> tgLeaveChannel(int channelId, {int accessHash = 0}) async =>
      throw UnsupportedError('Telegram is unavailable');

  Future<TelegramMessagesResult> tgMessages(
    int channelId, {
    int accessHash = 0,
    int offsetId = 0,
    int limit = 30,
    String query = '',
    TelegramMediaFilter mediaFilter = TelegramMediaFilter.all,
    String hashtag = '',
    bool private = false,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<List<ChannelMessage>> tgMessagesByIds(
    int channelId,
    List<int> messageIds, {
    int accessHash = 0,
    bool private = false,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<void> tgClearMedia({
    bool privateOnly = false,
    List<int> channelIds = const [],
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<void> cancelTelegramSaves() async {}

  Future<void> tgPrefetchMedia(String mediaKey) async {}

  Future<void> tgMarkRead(
    int channelId,
    int messageId, {
    int accessHash = 0,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<TelegramSavedMedia> tgSaveMedia(
    String mediaKey, {
    String file = '',
    bool private = false,
  }) async => throw UnsupportedError('Telegram is unavailable');

  Future<void> syncIncognito(String mode, {bool clear = false}) async {}
  Future<void> resetNetwork({bool preserveTelegram = false}) async {}
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {
    DiaryService.add('[Video] $message');
  }

  Future<ResourceSettings> resourceSettings() async => const ResourceSettings();
  Future<ResourceSettings> syncNetworkSettings() => resourceSettings();
  bool get supportsWebDavTransport => false;
  Future<Map<String, dynamic>> webDavRequest(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int>? body,
    int? maxBytes,
  ) async => throw AppFailure(tr('当前环境不支持 WebDAV 核心网络'));
  Future<Map<String, Object?>> exportSyncPreferences(LocalStore store) =>
      store.exportSyncPreferences();
  Future<bool> applySyncPreferences(
    LocalStore store,
    Map<String, Object?> data, {
    required int epoch,
  }) => store.applySyncPreferences(data, epoch: epoch);
  Future<Map<String, Object?>> exportSyncSources(LocalStore store) async {
    final data = await store.exportSyncSources(
      includeSubscriptions: !supportsSourceManagement,
    );
    if (supportsSourceManagement) {
      data['moduleRepositories'] = [
        for (final repository in await moduleRepositories())
          ?safeSyncRepository(repository.toJson()),
      ];
    }
    return data;
  }

  Future<bool> applySyncSources(
    LocalStore store,
    Map<String, Object?> data, {
    required int epoch,
  }) async {
    if (store.locked || store.profileEpoch != epoch || !store.profile.admin) {
      return false;
    }
    if (data['moduleRepositories'] case final List rows
        when supportsSourceManagement) {
      final incoming = <ModuleRepository>[
        for (final row in rows.take(customModuleRepositoryLimit))
          if (safeSyncRepository(row) case final safe?)
            ModuleRepository.fromJson(Map<String, dynamic>.from(safe)),
      ];
      final current = await moduleRepositories();
      final byUrl = {
        for (final repository in current) repository.url: repository,
      };
      final merged = [
        for (final repository in incoming)
          ModuleRepository(
            id: byUrl[repository.url]?.id ?? repository.id,
            name: repository.name,
            url: repository.url,
            enabled: repository.enabled,
            autoUpdate: repository.autoUpdate,
            priority: repository.priority,
          ),
        for (final repository in current)
          if (!safeSyncUrl(repository.url)) repository,
      ];
      await saveModuleRepositories(
        merged.take(customModuleRepositoryLimit).toList(),
      );
    }
    return store.applySyncSources(
      data,
      epoch: epoch,
      applySubscriptions: !supportsSourceManagement,
    );
  }

  Future<String> loadWebDavCredential() async => '';
  Future<void> saveWebDavCredential(String credential) async {}
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async => throw AppFailure(tr('当前环境不支持资源设置'));
  final catalogUpdates = CatalogUpdates();
  late final sourceHealth = SourceHealthRegistry(checkSourceHealth);
  Future<List<SourceHealth>> checkSourceHealth(List<String> ids) async =>
      const [];
  final _downloadListeners = <VoidCallback>[];
  void addDownloadListener(VoidCallback listener) =>
      _downloadListeners.add(listener);
  void removeDownloadListener(VoidCallback listener) =>
      _downloadListeners.remove(listener);
  void notifyDownloadsChanged() {
    for (final listener in List.of(_downloadListeners)) {
      listener();
    }
  }

  Future<void> cancelPreload() async {}
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async => null;
  Future<List<CastDevice>> castDevices() async =>
      throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castDiscoverStart() async {}
  Future<void> castDiscoverStop() async {}
  Future<({List<CastDevice> items, bool searching})> castDiscoverPoll() async =>
      (items: await castDevices(), searching: false);
  Future<CastDevice> castAddDevice(String address) async =>
      throw AppFailure(tr('当前环境不支持投屏'));
  Future<CastDevice> castProbeDevice(String address) async =>
      throw AppFailure(tr('当前环境不支持投屏'));
  Future<CastPlayResult> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<CastNextResult> castSetNext(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async => (supported: false, mode: 'relay');
  Future<CastStatus> castStatus() async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castSetVolume(int volume) async {}
  Future<void> castSetMute(bool muted) async {}
  Future<void> castControl(String command, {double position = 0}) async {}
  Future<void> cancelDanmaku() async {}
  Future<Map<String, dynamic>?> seekPreview(String session) async => null;
  Future<void> cancelSeekPreview(String session) async {}
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => throw AppFailure(tr('当前环境不支持弹幕'));
  Future<OpenDanmakuMatch> openDanmakuMatch(
    String serverUrl,
    String title,
    int episodeNumber,
    String episodeLabel,
  ) async => (best: null, candidates: <OpenDanmakuEpisode>[]);
  Future<List<OpenDanmakuGroup>> openDanmakuSearch(
    String serverUrl,
    String keyword,
  ) async => const [];
  Future<List<DanmakuItem>> openDanmakuComments(
    String serverUrl,
    int episodeId,
  ) async => const [];
  Future<void> cancelCatalog({String source = '', String lane = ''}) async {}
  Future<void> cancelCatalogPrefetch({
    String keepSource = '',
    String keepLane = '',
  }) async {}
  Future<void> cancelSearch({String scope = ''}) async {}
  Future<void> cancelSuggestions({String scope = ''}) async {}
  Future<void> cancelRecommendations() async {}
  Future<void> cancelDetail({String scope = ''}) async {}
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  Future<List<DramaSeason>> seasons(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async => const [];
  Future<Drama> followCheck(Drama drama) async => (await detail(drama)).drama;
  Future<List<DramaSeason>> followSeasons(Drama drama) async => seasons(drama);
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持推荐'));
  Future<CatalogPage> cachedRecommendations(
    String source,
    String genre,
  ) async => CatalogPage(const []);
  Future<List<RankingBoard>> rankingBoards() async => const [];
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持榜单'));
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => [CatalogCategory.all];
  bool get supportsSourceManagement => false;
  Future<List<SourceModule>> modules() async => const [];
  Future<Uint8List> exportModuleBundle(List<String> ids) async =>
      throw AppFailure(tr('当前环境不支持导出站源'));
  Future<Uint8List> exportBackupArchive(String content) async =>
      throw AppFailure(tr('当前环境不支持备份站源文件'));
  Future<BackupArchive> prepareBackupArchive(String file) async =>
      throw AppFailure(tr('当前环境不支持备份站源文件'));
  Future<ModuleStore> moduleIndex({
    bool force = false,
    bool updatesOnly = false,
    String repositoryId = '',
  }) async => throw AppFailure(tr('当前环境不支持模块商店'));
  Future<List<ModuleRepository>> moduleRepositories() async => const [];
  Future<List<ModuleRepository>> saveModuleRepository(
    ModuleRepository repository,
  ) async => throw AppFailure(tr('当前环境不支持模块商店'));
  Future<List<ModuleRepository>> saveModuleRepositories(
    List<ModuleRepository> repositories,
  ) async => throw AppFailure(tr('当前环境不支持模块商店'));
  Future<List<ModuleRepository>> deleteModuleRepository(String id) async =>
      throw AppFailure(tr('当前环境不支持模块商店'));
  Future<ModuleRepositoryProbe> testModuleRepository(String url) async =>
      throw AppFailure(tr('当前环境不支持模块商店'));
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    String repositoryId = '',
    String repositoryUrl = '',
    String version = '',
    bool bundled = false,
  }) async => throw AppFailure(tr('当前环境不支持安装模块'));
  Future<List<ModuleBundleItem>> prepareModuleBundle(String file) async =>
      throw AppFailure(tr('当前环境不支持安装模块'));
  Future<void> discardModulePackages(List<String> tokens) async {}
  Future<String> installModule(String token, {String? restoreId}) async =>
      throw AppFailure(tr('当前环境不支持安装模块'));
  Future<void> uninstallModule(String id) async =>
      throw AppFailure(tr('当前环境不支持卸载模块'));
  Map<String, int> missingSourceDownloads() => const {};
  Future<void> removeMissingDownloads(String source, int count) async =>
      throw AppFailure(tr('当前环境不支持下载'));
  Future<List<String>> suggestions(
    String source,
    String query, {
    String scope = '',
  }) async => const [];
  Future<Map<String, dynamic>> storage() async => {};
  Future<void> checkStorageSpace(int bytes, {String directory = ''}) async {
    final free = (await storage())['free'];
    if (bytes < 0 ||
        free is int && free >= 0 && free < bytes + 128 * 1024 * 1024) {
      throw AppFailure(tr('存储空间不足，已停止操作以保护现有文件，请清理空间后重试'));
    }
  }

  Future<String> downloadDirectory() async =>
      (await storage())['directory'] as String? ?? '';
  Future<({String path, String reason})> moveDownloads(
    String directory,
  ) async => throw AppFailure(tr('当前环境不支持迁移'));
  Future<int> workLease(String id, String command) async => 0;
  Future<void> downloadPolicy({
    int hlsConcurrency = 6,
    int speedLimitKBps = 0,
    String playbackState = '',
  }) async {}
  Future<void> playbackActivity(String state, {String session = ''}) async {}
  Future<int> cacheBytes() async => 0;
  Future<void> clearCache() async => throw AppFailure(tr('当前环境不支持清理缓存'));
  Future<List<String>> deleteAllData() async =>
      throw AppFailure(tr('当前环境不支持删除数据'));
  bool get supportsDownloads => false;
  Future<List<DownloadJob>> downloads() async => [];
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async => throw AppFailure(tr('当前环境不支持下载'));
  Future<void> controlDownloads(String command, {String id = ''}) async {}
  Future<DownloadConversion> beginConversion(String id) async =>
      throw AppFailure(tr('当前环境不支持处理下载'));
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {}
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async =>
      throw AppFailure(tr('当前环境不支持缓存弹幕'));
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    final completed = <String>[], failures = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        await controlDownloads(command, id: id);
        completed.add(id);
      } catch (error) {
        failures[id] = error.toString();
      }
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }

  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => enqueueDownloads(detail, episodes, quality: quality);
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      null;
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolve(drama, episode, quality: quality);
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;
  Future<SourceAccount> sourceAccount(String source) async =>
      const SourceAccount();
  Future<SliderCaptcha> sourceAccountCaptcha(String source) async =>
      throw AppFailure(tr('当前版本不支持登录此站源'));
  Future<SourceAccount> sourceAccountLogin(
    String source,
    Map<String, Object?> payload,
  ) async => throw AppFailure(tr('当前版本不支持登录此站源'));
  Future<SourceAccount> sourceAccountLogout(String source) async =>
      const SourceAccount();
  Future<String> installId() async => '';
  Future<SourceAccount> ensureGuestSourceAccount(String source) async =>
      sourceAccount(source);
  Future<void> initialize();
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
  });
  Future<CatalogPage> cached(
    String source, {
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
  });
  Future<CoverAsset> cover(Drama drama, {bool force = false});
  void clearMemoryCovers() {}
  bool coverCached(Drama drama) => false;
  String? knownCover(Drama drama) => null;
  CoverAsset? cachedCover(Drama drama) => null;
  Future<DramaDetail> detail(
    Drama drama, {
    bool force = false,
    String scope = '',
  });
  Future<PlaybackPlan> resolve(Drama drama, Episode episode, {int quality = 0});
  Future<PlaybackPlan> fallback(PlaybackPlan current);
  Future<PlaybackPlan> switchRoute(PlaybackPlan current, int index) =>
      throw AppFailure(tr('该集没有其他可用的播放线路'));
  Future<void> cancelPlayback();
  Future<void> release(String session);
}

typedef _CoverScope = ({
  LocalStore? store,
  int? user,
  int cache,
  bool incognito,
});

typedef _ActiveRead = ({int sequence, bool search, String scope});

class NativeRepository extends AppRepository {
  static const telegramApiId = String.fromEnvironment('TELEGRAM_API_ID');
  static const telegramApiHash = String.fromEnvironment('TELEGRAM_API_HASH');
  static const _maxMemoryCoverBytes = 24 * 1024 * 1024;
  static final _coverDecoder = CoverDecoder();
  static final _fileCovers = <String, CoverAsset>{};
  static final _memoryCovers = <String, CoverAsset>{};
  static var _memoryCoverBytes = 0;
  static var _coverGeneration = 0;
  final _coverRequests = <(_CoverScope, String, String), Future<CoverAsset>>{};
  NativeRepository({
    this.background = false,
    this.lowPower,
    Future<Map<String, dynamic>> Function(String)? request,
  }) : _request = request == null
           ? _NativeWorkers.request
           : ((input) => request(jsonEncode(input)));
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>) _request;

  @override
  Future<TelegramAuthStatus> tgStatus() async {
    return TelegramAuthStatus.fromJson(await _call({'action': 'tgStatus'}));
  }

  @override
  Future<TelegramAuthStatus> tgSaveCredentials({
    required int apiId,
    required String apiHash,
    bool clear = false,
  }) async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(
      await _call({
        'action': 'tgSaveCredentials',
        'apiId': apiId,
        'apiHash': apiHash,
        'clear': clear,
      }),
    );
  }

  @override
  Future<TelegramConnectionResult> tgTestConnection() async {
    return TelegramConnectionResult.fromJson(
      await _call({'action': 'tgTestConnection'}),
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthStartQr() async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(
      await _call({'action': 'tgAuthStartQr'}),
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthSendCode(String phone) async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(
      await _call({'action': 'tgAuthSendCode', 'phone': phone}),
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthVerifyCode(String code) async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(
      await _call({'action': 'tgAuthVerifyCode', 'code': code}),
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthVerifyPassword(String password) async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(
      await _call({'action': 'tgAuthVerifyPassword', 'password': password}),
    );
  }

  @override
  Future<TelegramAuthStatus> tgAuthCancel() async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(await _call({'action': 'tgAuthCancel'}));
  }

  @override
  Future<TelegramAuthStatus> tgAuthLogout() async {
    _adminPermission();
    return TelegramAuthStatus.fromJson(await _call({'action': 'tgAuthLogout'}));
  }

  @override
  Future<TelegramDialogsResult> tgDialogs({
    int limit = 40,
    TelegramDialogCursor? cursor,
  }) async => TelegramDialogsResult.fromJson(
    await _read('telegram-directory', {
      'action': 'tgDialogs',
      'limit': limit,
      if (cursor != null) 'cursor': cursor.toJson(),
    }),
  );

  @override
  Future<List<TelegramChannel>> tgChannelSnapshots(
    List<TelegramChannel> channels,
  ) async {
    final result = await _read('telegram-directory-snapshots', {
      'action': 'tgChannelSnapshots',
      'channels': [
        for (final channel in channels)
          {'channelId': channel.channelId, 'accessHash': channel.accessHash},
      ],
      'private': true,
    });
    return (result['items'] as List<dynamic>)
        .map((item) => TelegramChannel.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<void> cancelTelegramReads({TelegramReadScope? scope}) =>
      _cancelReads(scope == null ? 'telegram-' : 'telegram-${scope.name}');

  @override
  Future<TelegramResolvedChannel> tgResolveChannel(
    String target, {
    bool private = false,
  }) async {
    return TelegramResolvedChannel.fromJson(
      await _call({
        'action': 'tgResolveChannel',
        'target': target,
        'private': private,
      }),
    );
  }

  @override
  Future<TelegramJoinResult> tgJoinChannel(String target) async {
    _adminPermission();
    return TelegramJoinResult.fromJson(
      await _call({'action': 'tgJoinChannel', 'target': target}),
    );
  }

  @override
  Future<void> tgLeaveChannel(int channelId, {int accessHash = 0}) async {
    _adminPermission();
    await _call({
      'action': 'tgLeaveChannel',
      'channelId': channelId,
      'accessHash': accessHash,
    });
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
    return TelegramMessagesResult.fromJson(
      await _read('telegram-history', {
        'action': 'tgMessages',
        'private': private,
        'channelId': channelId,
        'accessHash': accessHash,
        'offsetId': offsetId,
        'limit': limit,
        'query': query,
        'mediaFilter': mediaFilter.name,
        'hashtag': hashtag,
      }),
    );
  }

  @override
  Future<void> tgMarkRead(
    int channelId,
    int messageId, {
    int accessHash = 0,
  }) async {
    _adminPermission();
    await _call({
      'action': 'tgMarkRead',
      'channelId': channelId,
      'messageId': messageId,
      'accessHash': accessHash,
    });
  }

  @override
  Future<TelegramSavedMedia> tgSaveMedia(
    String mediaKey, {
    String file = '',
    bool private = false,
  }) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    final vaultEpoch = access?.telegramVaultEpoch;
    await _prepareDownloadTransfer();
    if (epoch != access?.profileEpoch) {
      throw AppFailure(tr('用户已切换，请重新操作'));
    }
    if (private &&
        access != null &&
        (vaultEpoch != access!.telegramVaultEpoch ||
            !access!.channelVaultUnlocked)) {
      throw AppFailure(tr('请先解锁私密区'));
    }
    return TelegramSavedMedia.fromJson(
      await _call({
        'action': 'tgSaveMedia',
        'private': private,
        'mediaKey': mediaKey,
        if (file.isNotEmpty) 'file': file,
      }, timeout: const Duration(hours: 24)),
    );
  }

  @override
  Future<List<ChannelMessage>> tgMessagesByIds(
    int channelId,
    List<int> messageIds, {
    int accessHash = 0,
    bool private = false,
  }) async {
    final result = await _read('telegram-bookmarks', {
      'action': 'tgMessagesByIds',
      'channelId': channelId,
      'accessHash': accessHash,
      'messageIds': messageIds,
      'private': private,
    }, scope: channelId.toString());
    return List.unmodifiable([
      for (final item in result['items'] as List)
        ChannelMessage.fromJson(Map<String, dynamic>.from(item as Map)),
    ]);
  }

  @override
  Future<void> tgClearMedia({
    bool privateOnly = false,
    List<int> channelIds = const [],
  }) async {
    await _call({
      'action': 'tgClearMedia',
      'private': privateOnly,
      if (privateOnly) 'channelIds': channelIds,
    });
  }

  @override
  Future<void> cancelTelegramSaves() async {
    await _call({'action': 'tgCancelSaves'});
  }

  @override
  Future<void> tgPrefetchMedia(String mediaKey) async {
    await _call({'action': 'tgPrefetchMedia', 'mediaKey': mediaKey});
  }

  Future<void> flushCatalog() async {
    if (_initialized) await _call({'action': 'flushCatalog'});
  }

  final bool background;
  final bool Function()? lowPower;
  LocalStore? access;
  final _readOwner = DateTime.now().microsecondsSinceEpoch.toString();
  int _readSequence = 0;
  final _activeReads = <String, _ActiveRead>{};
  bool _initialized = false;

  void _adminPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可修改本机资源设置'));
    }
  }

  @override
  Future<ResourceSettings> resourceSettings() async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({'action': 'resourceSettings'}),
    );
  }

  @override
  Future<ResourceSettings> syncNetworkSettings() async =>
      ResourceSettings.fromJson(await _call({'action': 'resourceSettings'}));

  @override
  bool get supportsWebDavTransport => true;

  @override
  Future<Map<String, dynamic>> webDavRequest(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int>? body,
    int? maxBytes,
  ) => _call({
    'action': 'webDavRequest',
    'method': method,
    'url': uri.toString(),
    'headers': headers,
    if (body != null) 'body': base64Encode(body),
    'maxBytes': maxBytes ?? 65536,
  }, timeout: const Duration(seconds: 25));

  Future<Map<String, dynamic>> storeAction(
    String operation, {
    String file = '',
    String directory = '',
    Object? value,
    Map<String, Object?>? patch,
    Map<String, Object?> files = const {},
    bool flush = true,
  }) => _call({
    'action': 'store',
    'command': operation,
    if (file.isNotEmpty) 'file': file,
    if (directory.isNotEmpty) 'directory': directory,
    if (operation == 'write') 'value': value,
    if (operation == 'replaceAll' || operation == 'patchLibrary')
      'files': files,
    if (operation == 'patch') 'patch': patch,
    if (operation == 'write' || operation == 'patch') 'flush': flush,
  });

  @override
  Future<String> loadWebDavCredential() async =>
      (await _call({
            'action': 'webDavCredential',
            'command': 'get',
          }))['credential']
          as String? ??
      '';

  @override
  Future<void> saveWebDavCredential(String credential) async {
    await _call({
      'action': 'webDavCredential',
      'command': credential.isEmpty ? 'delete' : 'save',
      'credential': credential,
    });
  }

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({
        'action': 'saveResourceSettings',
        'settings': settings.toJson(),
      }),
    );
  }

  Future<Map<String, dynamic>> _read(
    String key,
    Map<String, dynamic> input, {
    Duration? timeout,
    bool search = false,
    String scope = '',
  }) async {
    final sequence = ++_readSequence;
    final session = scope.isEmpty ? key : '$key:$scope';
    _activeReads[session] = (sequence: sequence, search: search, scope: scope);
    try {
      return await _call({
        ...input,
        'session': '$_readOwner:$session',
        'sequence': sequence,
      }, timeout: timeout);
    } finally {
      if (_activeReads[session]?.sequence == sequence) {
        _activeReads.remove(session);
      }
    }
  }

  Future<void> _cancelReads(String prefix, {String scope = ''}) async {
    await _cancelReadEntries(
      _activeReads.entries
          .where(
            (entry) =>
                entry.key.startsWith(prefix) &&
                (scope.isEmpty || entry.value.scope == scope),
          )
          .toList(),
    );
  }

  Future<void> _cancelReadEntries(
    List<MapEntry<String, _ActiveRead>> reads,
  ) async {
    await Future.wait(
      reads.map((entry) async {
        try {
          await _call({
            'action': 'cancelRead',
            'session': '$_readOwner:${entry.key}',
            'sequence': entry.value.sequence,
          });
        } catch (_) {}
      }),
    );
  }

  @override
  Future<void> cancelDanmaku() => _cancelReads('danmaku');

  @override
  Future<Map<String, dynamic>?> seekPreview(String session) => _read(
    'seekPreview',
    {'action': 'seekPreview', 'playbackSession': session},
    scope: session,
    timeout: const Duration(seconds: 2),
  );

  @override
  Future<void> cancelSeekPreview(String session) =>
      _cancelReads('seekPreview', scope: session);

  @override
  Future<void> cancelPreload() => _cancelReads('preload');

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async => PlaybackPlan.fromJson(
    await _read('preload', {
      'action': 'preload',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'force': online || access?.canDownload == false,
    }),
  );

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    if (!plan.hasDanmaku) {
      throw AppFailure(tr('本集暂不支持弹幕'));
    }
    return DanmakuPage.fromJson(
      await _read('danmaku', {
        'action': 'danmaku',
        'playbackSession': plan.session,
        'startMs': startMs,
        'durationMs': durationMs,
      }),
      episodeId: plan.danmakuId,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  static const _openDanmakuTimeout = Duration(seconds: 17);

  @override
  Future<OpenDanmakuMatch> openDanmakuMatch(
    String serverUrl,
    String title,
    int episodeNumber,
    String episodeLabel,
  ) async {
    final data = await _call({
      'action': 'openDanmakuMatch',
      'serverUrl': serverUrl,
      'title': title,
      'episodeNumber': episodeNumber,
      'episodeLabel': episodeLabel,
    }, timeout: _openDanmakuTimeout);
    return (
      best: OpenDanmakuEpisode.read(data['best']),
      candidates: _openEpisodes(data['candidates']),
    );
  }

  static List<OpenDanmakuEpisode> _openEpisodes(
    Object? value, {
    String title = '',
  }) => value is List
      ? [
          for (final row in value.take(500))
            ..._readOpenEpisode(row, title: title),
        ]
      : const [];

  static List<OpenDanmakuEpisode> _readOpenEpisode(
    Object? row, {
    required String title,
  }) => switch (OpenDanmakuEpisode.read(row, title: title)) {
    final episode? => [episode],
    _ => const [],
  };

  @override
  Future<List<OpenDanmakuGroup>> openDanmakuSearch(
    String serverUrl,
    String keyword,
  ) async {
    final data = await _call({
      'action': 'openDanmakuSearch',
      'serverUrl': serverUrl,
      'keyword': keyword,
    }, timeout: _openDanmakuTimeout);
    final rows = data['animes'];
    if (rows is! List) return const [];
    return [
      for (final row in rows.whereType<Map>().take(80)) ..._readOpenGroup(row),
    ];
  }

  static List<OpenDanmakuGroup> _readOpenGroup(Map row) {
    final title = row['animeTitle'];
    if (title is! String) return const [];
    return [
      (title: title, episodes: _openEpisodes(row['episodes'], title: title)),
    ];
  }

  @override
  Future<List<DanmakuItem>> openDanmakuComments(
    String serverUrl,
    int episodeId,
  ) async {
    final data = await _call({
      'action': 'openDanmakuComments',
      'serverUrl': serverUrl,
      'episodeId': episodeId,
    }, timeout: _openDanmakuTimeout);
    final rows = data['items'];
    if (rows is! List) return const [];
    return [
      for (final row in rows.whereType<Map>().take(danmakuMaxItems))
        ..._readOpenItem(row),
    ];
  }

  static List<DanmakuItem> _readOpenItem(Map row) {
    final item = DanmakuItem.read(row);
    return item == null ? const [] : [item];
  }

  CastDevice _castDevice(Map row) => (
    id: row['id'] as String? ?? '',
    udn: row['udn'] as String? ?? '',
    name: row['name'] as String? ?? '',
    hasVolume: row['hasVolume'] == true,
  );

  List<CastDevice> _castDevices(Object? value) => [
    for (final row in (value as List? ?? const []).whereType<Map>())
      _castDevice(row),
  ];

  @override
  Future<List<CastDevice>> castDevices() async {
    final result = await _call({'action': 'cast', 'command': 'discover'});
    return _castDevices(result['items']);
  }

  @override
  Future<void> castDiscoverStart() async {
    await _call({'action': 'cast', 'command': 'discoverStart'});
  }

  @override
  Future<void> castDiscoverStop() async {
    await _call({'action': 'cast', 'command': 'discoverStop'});
  }

  @override
  Future<({List<CastDevice> items, bool searching})> castDiscoverPoll() async {
    final result = await _call({'action': 'cast', 'command': 'discoverPoll'});
    return (
      items: _castDevices(result['items']),
      searching: result['searching'] == true,
    );
  }

  @override
  Future<CastDevice> castAddDevice(String address) async {
    final result = await _call({
      'action': 'cast',
      'command': 'addDevice',
      'url': address.trim(),
    });
    return _castDevice(result);
  }

  @override
  Future<CastDevice> castProbeDevice(String address) async {
    final result = await _call({
      'action': 'cast',
      'command': 'probeDevice',
      'url': address.trim(),
    });
    return _castDevice(result);
  }

  @override
  Future<CastPlayResult> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async {
    final result = await _call({
      'action': 'cast',
      'command': 'play',
      'device': device.id,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'routeIndex': routeIndex,
      'startMs': (position * 1000).round(),
      'relayMode': relayMode,
      'cover': cover,
      'durationMs': durationMs,
    });
    return (
      name: result['name'] as String? ?? device.name,
      mode: result['mode'] as String? ?? 'relay',
      vpnWarning: result['vpnWarning'] == true,
    );
  }

  @override
  Future<CastNextResult> castSetNext(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    int routeIndex = 0,
    String relayMode = 'auto',
    String cover = '',
    int durationMs = 0,
  }) async {
    final result = await _call({
      'action': 'cast',
      'command': 'setNext',
      'device': device.id,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'routeIndex': routeIndex,
      'relayMode': relayMode,
      'cover': cover,
      'durationMs': durationMs,
    });
    return (
      supported: result['supported'] == true,
      mode: result['mode'] as String? ?? 'relay',
    );
  }

  @override
  Future<CastStatus> castStatus() async {
    final result = await _call({'action': 'cast', 'command': 'status'});
    return (
      state: result['state'] as String? ?? 'stopped',
      transportState: result['transportState'] as String? ?? '',
      mode: result['mode'] as String? ?? 'relay',
      vpnWarning: result['vpnWarning'] == true,
      relTimeValid: result['relTimeValid'] != false,
      advancedToNext: result['advancedToNext'] == true,
      trackGeneration: intValue(result['trackGeneration']),
      position: intValue(result['positionMs']) / 1000,
      duration: intValue(result['durationMs']) / 1000,
      canVolume: result['canVolume'] == true,
      volume: intValue(result['volume']).clamp(0, 100),
      volumeKnown: result['volumeKnown'] == true,
      muted: result['muted'] == true,
      mutedKnown: result['mutedKnown'] == true,
    );
  }

  @override
  Future<void> castSetVolume(int volume) async {
    await _call({
      'action': 'cast',
      'command': 'volume',
      'volume': volume.clamp(0, 100),
    });
  }

  @override
  Future<void> castSetMute(bool muted) async {
    await _call({'action': 'cast', 'command': 'mute', 'muted': muted});
  }

  @override
  Future<void> castControl(String command, {double position = 0}) async {
    await _call({
      'action': 'cast',
      'command': command,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<void> cancelCatalog({String source = '', String lane = ''}) {
    if (source.isEmpty) return _cancelReads('catalog-');
    return _cancelReadEntries(
      _activeReads.entries
          .where(
            (entry) =>
                entry.key ==
                    (lane.isEmpty
                        ? 'catalog-$source'
                        : 'catalog-$source-$lane') &&
                !entry.value.search,
          )
          .toList(),
    );
  }

  @override
  Future<void> cancelCatalogPrefetch({
    String keepSource = '',
    String keepLane = '',
  }) async {
    final keep = keepSource.isNotEmpty && keepLane.isNotEmpty
        ? 'catalog-$keepSource-$keepLane'
        : '';
    await _cancelReadEntries(
      _activeReads.entries
          .where(
            (entry) =>
                (entry.key.endsWith('-ahead') ||
                    entry.key.endsWith('-behind')) &&
                entry.key != keep,
          )
          .toList(),
    );
  }

  @override
  Future<void> cancelSearch({String scope = ''}) => _cancelReadEntries(
    _activeReads.entries
        .where(
          (entry) =>
              entry.value.search &&
              (scope.isEmpty || entry.value.scope == scope),
        )
        .toList(),
  );

  @override
  Future<void> cancelSuggestions({String scope = ''}) =>
      _cancelReads('suggestions', scope: scope);

  @override
  Future<void> cancelRecommendations() => _cancelReads('recommendations-');
  @override
  Future<void> cancelDetail({String scope = ''}) async {
    final detailKey = scope.isEmpty ? 'detail' : 'detail-$scope';
    final seasonsKey = scope.isEmpty ? 'seasons' : 'seasons-$scope';
    await _cancelReadEntries(
      _activeReads.entries
          .where((entry) => entry.key == detailKey || entry.key == seasonsKey)
          .toList(),
    );
  }

  @override
  Future<CatalogPage> cachedRecommendations(String source, String genre) async {
    _authorize(source, browse: true);
    try {
      return CatalogPage.fromJson(
        await _call({
          'action': 'cachedRecommendations',
          'source': source,
          'category': genre,
        }),
      );
    } catch (_) {
      return CatalogPage(const []);
    }
  }

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    _authorize(source, browse: true);
    return CatalogPage.fromJson(
      await _read('recommendations-$source-$genre', {
        'action': 'recommendations',
        'source': source,
        'category': genre,
        'command': more ? 'more' : '',
        'force': force,
      }),
    );
  }

  @override
  Future<Drama?> supplementMetadata(Drama drama) async {
    if (!SourceSite.byId(drama.source).metadata) return null;
    final result = await _read('metadata', {
      'action': 'metadata',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<Drama> followCheck(Drama drama) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followCheck',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<List<DramaSeason>> followSeasons(Drama drama) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followSeasons',
      'drama': drama.toJson(),
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  bool get supportsSourceManagement => true;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    if (access != null && !access!.locked && !access!.canBrowse) {
      return const [];
    }
    final result = await _call({'action': 'rankingBoards'});
    return [
          for (final row in result['items'] as List? ?? [])
            RankingBoard.fromJson(Map<String, dynamic>.from(row as Map)),
        ]
        .where(
          (board) =>
              SourceSite.isAvailable(board.source) &&
              (access?.allowsSource(board.source) ?? true),
        )
        .toList();
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    _authorize(board.source, browse: true);
    return RankingPage.fromJson(
      await _call({
        'action': 'rankings',
        'board': board.id,
        'page': page,
        'force': force,
      }),
    );
  }

  void _authorize(String source, {bool download = false, bool browse = false}) {
    if (!SourceSite.isAvailable(source)) {
      throw AppFailure(tr('当前版本不包含此站源'));
    }
    if (access == null) return;
    if (!access!.allowsSource(source) ||
        download && !access!.canDownload ||
        browse && !access!.canBrowse) {
      throw AppFailure(tr('当前用户没有此操作权限'));
    }
  }

  void _downloadPermission() {
    if (access != null && (access!.locked || !access!.canDownload)) {
      throw AppFailure(tr('当前用户仅支持在线观看'));
    }
  }

  @override
  Future<List<String>> suggestions(
    String source,
    String query, {
    String scope = '',
  }) async {
    _authorize(source, browse: true);
    final result = await _read('suggestions', {
      'action': 'suggestions',
      'source': source,
      'query': query,
    }, scope: scope);
    return (result['items'] as List? ?? []).whereType<String>().toList();
  }

  @override
  Future<String> downloadDirectory() async {
    _downloadPermission();
    return (await _call({'action': 'downloadDirectory'}))['directory']
            as String? ??
        '';
  }

  @override
  Future<Map<String, dynamic>> storage() async {
    _downloadPermission();
    return _call({'action': 'storage'});
  }

  @override
  Future<void> downloadPolicy({
    int hlsConcurrency = 6,
    int speedLimitKBps = 0,
    String playbackState = '',
  }) async {
    await _call({
      'action': 'downloadPolicy',
      'hlsConcurrency': hlsConcurrency.clamp(1, 8),
      'speedLimitKBps': speedLimitKBps.clamp(0, 102400),
      if (playbackState.isNotEmpty) 'playbackState': playbackState,
    });
  }

  @override
  Future<void> playbackActivity(String state, {String session = ''}) async {
    await _call({
      'action': 'playbackActivity',
      'playbackState': state,
      'playbackSession': session,
    });
  }

  @override
  Future<void> checkStorageSpace(int bytes, {String directory = ''}) async {
    _downloadPermission();
    await _call({
      'action': 'storageSpace',
      'bytes': bytes,
      if (directory.isNotEmpty) 'directory': directory,
    });
  }

  Future<void> _prepareDownloadTransfer() async {
    final preferences = access?.downloadPreferences;
    if (await AppDevice.downloadNetworkBlocked(preferences?.wifiOnly == true)) {
      throw AppFailure(tr('当前为移动网络，已按仅 Wi-Fi 设置暂停下载'));
    }
    await downloadPolicy(
      hlsConcurrency: preferences?.hlsConcurrency ?? 6,
      speedLimitKBps: preferences?.speedLimitKBps ?? 0,
    );
    await BackgroundDownloads.ensureStarted(this);
  }

  @override
  Future<({String path, String reason})> moveDownloads(String directory) async {
    _downloadPermission();
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可更改下载目录'));
    }
    await BackgroundDownloads.ensureStarted(this);
    await workLease('storage', 'start');
    try {
      final result = await _call({
        'action': 'moveDownloads',
        'directory': directory,
      });
      notifyDownloadsChanged();
      return (
        path: result['leftover'] as String? ?? '',
        reason: result['leftoverReason'] as String? ?? '',
      );
    } finally {
      await workLease('storage', 'end');
    }
  }

  @override
  Future<int> workLease(String id, String command) async => intValue(
    (await _call({
      'action': 'workLease',
      'jobId': id,
      'command': command,
    }))['count'],
  );

  @override
  Future<int> cacheBytes() async =>
      intValue((await _call({'action': 'cache'}))['bytes']);

  @override
  Future<void> clearCache() async {
    await _call({'action': 'clearCache'});
    _clearCoverCache();
  }

  void _clearCoverCache() {
    _fileCovers.clear();
    clearMemoryCovers();
  }

  @override
  void clearMemoryCovers() {
    _coverGeneration++;
    _memoryCovers.clear();
    _memoryCoverBytes = 0;
  }

  @override
  Future<void> syncIncognito(String mode, {bool clear = false}) async {
    if (clear) clearMemoryCovers();
    await _call({'action': 'setIncognito', 'incognito': mode, 'clear': clear});
  }

  @override
  Future<void> resetNetwork({bool preserveTelegram = false}) async {
    if (!_initialized) return;
    await _call({
      'action': 'resetNetwork',
      'preserveTelegram': preserveTelegram,
    });
  }

  @override
  Future<List<String>> deleteAllData() async {
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可删除全部数据'));
    }
    await workLease('storage', 'start');
    try {
      final result = await _call({'action': 'deleteAllData'});
      _clearCoverCache();
      notifyDownloadsChanged();
      return [
        for (final item in result['leftover'] as List? ?? const []) '$item',
      ];
    } catch (_) {
      await workLease('storage', 'end');
      rethrow;
    }
  }

  int _playbackSequence = DateTime.now().microsecondsSinceEpoch;
  (String, List<DownloadJob>) _downloadCache = ('', const []);
  Map<String, int> _missingDownloads = const {};
  List<DownloadJob> _visibleDownloads = const [];

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      (await _call({
        'action': 'sourceDevices',
        'source': source,
        if (register) 'command': 'register',
      }))['ready'] ==
      true;

  void _sourceAccountPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可登录或退出站源账号'));
    }
  }

  @override
  Future<SourceAccount> sourceAccount(String source) async =>
      SourceAccount.fromJson(
        await _call({'action': 'sourceAccount', 'source': source}),
      );

  @override
  Future<SliderCaptcha> sourceAccountCaptcha(String source) async {
    _sourceAccountPermission();
    return SliderCaptcha.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'captcha',
      }),
    );
  }

  @override
  Future<SourceAccount> sourceAccountLogin(
    String source,
    Map<String, Object?> payload,
  ) async {
    _sourceAccountPermission();
    return SourceAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'login',
        'account': payload,
      }),
    );
  }

  @override
  Future<SourceAccount> sourceAccountLogout(String source) async {
    _sourceAccountPermission();
    return SourceAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'logout',
      }),
    );
  }

  @override
  Future<String> installId() async =>
      (await _call({'action': 'installId'}))['id'] as String? ?? '';

  final _guestLogins = <String, Future<SourceAccount>>{};

  @override
  Future<SourceAccount> ensureGuestSourceAccount(String source) async {
    _sourceAccountPermission();
    final pending = _guestLogins[source];
    if (pending != null) return pending;
    late final Future<SourceAccount> future;
    future = _ensureGuestSourceAccount(source).whenComplete(() {
      if (identical(_guestLogins[source], future)) {
        _guestLogins.remove(source);
      }
    });
    _guestLogins[source] = future;
    return future;
  }

  Future<SourceAccount> _ensureGuestSourceAccount(String source) async {
    final current = await sourceAccount(source);
    if (current.loggedIn || !current.guest) return current;
    final id = (await installId()).trim();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
      throw AppFailure(tr('设备号无效'));
    }
    final slider = current.usesSliderCaptcha;
    try {
      final registered = await _guestAccount(
        source,
        'register',
        id,
        slider: slider,
      );
      if (registered.loggedIn) return registered;
    } catch (failure) {
      if (!_guestAccountExists(failure)) rethrow;
    }
    return _guestAccount(source, 'login', id, slider: slider);
  }

  Future<SourceAccount> _guestAccount(
    String source,
    String command,
    String id, {
    required bool slider,
  }) async {
    final account = <String, Object?>{'identifier': id, 'password': id};
    Future<SourceAccount> submit() async => SourceAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': command,
        'account': account,
      }),
    );
    if (!slider) return submit();
    final scene = command == 'register' ? 'register' : 'login';
    for (var attempt = 0; attempt < 3; attempt++) {
      final captcha = await _guestCaptcha(source, scene);
      final track = await solveSliderCaptcha(captcha);
      account['captchaId'] = captcha.id;
      account['track'] = track.toJson();
      try {
        return await submit();
      } catch (failure) {
        if (attempt == 2 || !_guestCaptchaFailure(failure)) rethrow;
      }
    }
    throw AppFailure(tr('安全验证失败'));
  }

  Future<SliderCaptcha> _guestCaptcha(String source, String scene) async =>
      SliderCaptcha.fromJson(
        await _call({
          'action': 'sourceAccount',
          'source': source,
          'command': 'captcha',
          'account': {'scene': scene},
        }),
      );

  bool _guestCaptchaFailure(Object failure) {
    final message = '$failure';
    return message.contains('安全验证') || message.contains('验证码');
  }

  bool _guestAccountExists(Object failure) {
    final message = '$failure';
    return message.contains('已存在') ||
        message.contains('已注册') ||
        message.contains('重复') ||
        message.contains('占用');
  }

  bool _inputIncognito(Map<String, dynamic> input) {
    final store = access;
    if (store == null || store.locked) return false;
    if (store.incognitoBrowse == 'all') return true;
    final direct = input['source'];
    if (direct is String && direct.isNotEmpty) return store.isIncognito(direct);
    final drama = input['drama'];
    if (drama is Map && drama['source'] is String) {
      return store.isIncognito(drama['source'] as String);
    }
    return false;
  }

  Future<Map<String, dynamic>> _call(
    Map<String, dynamic> input, {
    Duration? timeout,
    bool verifiedBackup = false,
  }) async {
    try {
      final action = input['action'] as String;
      final unrestricted =
          verifiedBackup ||
          {
            'initialize',
            'release',
            'cancelPlayback',
            'cancelRead',
            'updateSystemProxy',
            'resetNetwork',
            'recordVideoDiagnostic',
            'setIncognito',
            'tgClearMedia',
            'tgCancelSaves',
            'store',
            'playbackActivity',
            'flushCatalog',
          }.contains(action) ||
          action == 'tgPrefetchMedia' && input['mediaKey'] == '' ||
          action == 'workLease' && input['command'] == 'end' ||
          action == 'finishConversion' ||
          action == 'cast' &&
              {'stop', 'active', 'discoverStop'}.contains(input['command']) ||
          action == 'lan' &&
              {
                'stop',
                'respond',
                'cancel',
                'disconnect',
              }.contains(input['command']);
      final epoch = access?.profileEpoch;
      if (!unrestricted && access?.locked == true) {
        throw AppFailure(tr('请先解锁当前用户'));
      }
      if (action.startsWith('tg') &&
          action != 'tgClearMedia' &&
          action != 'tgCancelSaves' &&
          !(action == 'tgPrefetchMedia' && input['mediaKey'] == '') &&
          access != null) {
        if (!access!.canBrowse) throw AppFailure(tr('当前用户不可浏览频道'));
        if (action == 'tgSaveMedia') _downloadPermission();
      }
      if ({
        'catalog',
        'cached',
        'categories',
        'recommendations',
        'cachedRecommendations',
        'suggestions',
      }.contains(action)) {
        _authorize(input['source'] as String, browse: true);
      }
      if ({
            'cover',
            'prepareCover',
            'detail',
            'seasons',
            'metadata',
            'resolve',
            'preload',
            'enqueueDownloads',
            'localPlayback',
          }.contains(action) ||
          action == 'cast' && {'play', 'setNext'}.contains(input['command'])) {
        _authorize(
          (input['drama'] as Map)['source'] as String,
          download: action == 'enqueueDownloads' || action == 'localPlayback',
        );
      }
      if (!unrestricted &&
          {
            'downloads',
            'controlDownloads',
            'controlDownloadBatch',
            'beginConversion',
            'cacheDownloadDanmaku',
            'storage',
            'storageSpace',
            'downloadDirectory',
            'moveDownloads',
            'workLease',
          }.contains(action)) {
        _downloadPermission();
      }
      if (action == 'resolve' && access != null && !access!.canDownload) {
        input['force'] = true;
      }
      if (!input.containsKey('incognito') && access != null) {
        input['incognito'] = access!.locked ? 'off' : access!.incognitoBrowse;
      }
      final preparing = action == 'prepareModule';
      if (epoch != null && preparing) {
        input['profileEpoch'] = epoch;
      }
      final response = await _request(input).timeout(
        timeout ??
            Duration(
              seconds: action == 'moveDownloads' || action == 'deleteAllData'
                  ? 620
                  : action == 'cacheDownloadDanmaku'
                  ? 130
                  : action == 'danmaku'
                  ? 15
                  : action == 'preload'
                  ? 20
                  : 70,
            ),
      );
      if (response['ok'] != true) {
        final sources = response['sources'];
        if (response['code'] == 'module_load' &&
            epoch == access?.profileEpoch &&
            sources is List) {
          _installSources(sources);
        }
        throw AppFailure.fromNative(response);
      }
      final data = response['data'];
      if (!unrestricted && epoch != access?.profileEpoch) {
        if (data is Map && (preparing || action == 'prepareModuleBundle')) {
          final tokens = <String>[
            if (data['token'] case final String token) token,
            if (data['items'] case final List items)
              for (final row in items)
                if (row case {'module': {'token': final String token}}) token,
          ];
          try {
            await discardModulePackages(tokens);
          } catch (_) {}
        }
        if (data is Map && data['session'] is String) {
          await release(data['session'] as String);
        }
        if (action == 'workLease' && input['command'] == 'start') {
          await workLease(input['jobId'] as String, 'end');
        }
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      if (action == 'tgMessagesByIds') return {'items': data as List};
      if (data is Map<String, dynamic>) return data;
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } on AppFailure {
      rethrow;
    } on TimeoutException {
      if (input['session'] is String &&
          input['sequence'] is int &&
          {
            'catalog',
            'categories',
            'suggestions',
            'recommendations',
            'metadata',
            'detail',
            'seasons',
            'danmaku',
            'seekPreview',
            'preload',
            'tgDialogs',
            'tgChannelSnapshots',
            'tgMessages',
            'tgMessagesByIds',
          }.contains(input['action'])) {
        unawaited(
          _call({
            'action': 'cancelRead',
            'session': input['session'],
            'sequence': input['sequence'],
          }).catchError((Object _) => <String, dynamic>{}),
        );
      }
      if (!_inputIncognito(input)) {
        DiaryService.add('[Core] ${input['action']} 超时');
      }
      throw AppFailure(
        const {
              'catalog',
              'categories',
              'suggestions',
              'recommendations',
              'rankings',
              'rankingBoards',
              'metadata',
              'danmaku',
              'preload',
              'detail',
              'seasons',
              'followCheck',
              'followSeasons',
              'resolve',
              'fallback',
            }.contains(input['action'])
            ? tr('站源响应超时，请重试')
            : tr('操作超时，请重试'),
      );
    } catch (error) {
      if (!_inputIncognito(input)) {
        DiaryService.add('[Core] ${input['action']} 调用异常：$error');
      }
      final text = '$error';
      throw AppFailure(
        error is UnsupportedError ||
                text.contains('Failed to load dynamic library') ||
                text.contains('Failed to lookup symbol')
            ? tr('本地核心加载失败，请使用完整安装包重新安装')
            : tr('应用内部出错，请重试；反复出现时请带上日记反馈'),
      );
    }
  }

  void _installSources(Object? rows) {
    SourceSite.install([
      for (final row in rows as List? ?? const [])
        SourceSite.fromJson(Map<String, dynamic>.from(row as Map)),
    ]);
    access?.sourcesChanged();
  }

  @override
  Future<List<SourceModule>> modules() async {
    _adminPermission();
    final result = await _call({'action': 'modules'});
    return [
      for (final row in result['items'] as List? ?? const [])
        SourceModule.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<Uint8List> exportModuleBundle(List<String> ids) async {
    _adminPermission();
    final epoch = access?.profileEpoch;
    void authorize() {
      _adminPermission();
      if (epoch != access?.profileEpoch) {
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
    }

    final result = await _call(
      {'action': 'exportModuleBundle', 'sourceIds': ids},
      verifiedBackup: true,
      timeout: const Duration(seconds: 190),
    );
    final file = File(result['file'] as String);
    try {
      authorize();
      final bytes = await file.readAsBytes();
      authorize();
      return bytes;
    } finally {
      await file.delete().catchError((Object error) {
        if (error is! FileSystemException) throw error;
        return file;
      });
    }
  }

  @override
  Future<Uint8List> exportBackupArchive(String content) async {
    _adminPermission();
    final epoch = access?.profileEpoch;
    final result = await _call({
      'action': 'exportBackupArchive',
      'body': content,
    }, verifiedBackup: true);
    final file = File(result['file'] as String);
    try {
      final bytes = await file.readAsBytes();
      _adminPermission();
      if (epoch != access?.profileEpoch) {
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      return bytes;
    } finally {
      await file.delete();
    }
  }

  @override
  Future<BackupArchive> prepareBackupArchive(String file) async {
    if (access?.configurationError == null) _adminPermission();
    final epoch = access?.profileEpoch;
    final result = await _call({
      'action': 'prepareBackupArchive',
      'file': file,
    }, verifiedBackup: true);
    final items = (result['items'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final tokens = [for (final item in items) item['token'] as String];
    Future<void> discard() async {
      if (tokens.isEmpty) return;
      try {
        await _call({
          'action': 'discardModulePackages',
          'tokens': tokens,
        }, verifiedBackup: true);
      } catch (_) {}
    }

    try {
      if (epoch != access?.profileEpoch) {
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      return (
        content: result['body'] as String,
        packages: (
          modules: Map<String, SourceModule>.unmodifiable({
            for (final item in items)
              item['id'] as String: SourceModule.fromJson(item),
          }),
          discard: discard,
        ),
      );
    } catch (_) {
      await discard();
      rethrow;
    }
  }

  @override
  Future<ModuleStore> moduleIndex({
    bool force = false,
    bool updatesOnly = false,
    String repositoryId = '',
  }) async {
    _adminPermission();
    return ModuleStore.fromJson(
      await _call({
        'action': 'moduleIndex',
        'force': force,
        'updatesOnly': updatesOnly,
        if (repositoryId.isNotEmpty) 'repositoryId': repositoryId,
      }, timeout: const Duration(seconds: 100)),
    );
  }

  Future<List<ModuleRepository>> _repositoryConfig(
    Map<String, dynamic> input, {
    bool verifiedBackup = false,
  }) async => moduleRepositoriesFromJson(
    await _call(input, verifiedBackup: verifiedBackup),
  );

  @override
  Future<List<ModuleRepository>> moduleRepositories() {
    _adminPermission();
    return _repositoryConfig({'action': 'moduleRepositories'});
  }

  @override
  Future<List<ModuleRepository>> saveModuleRepository(
    ModuleRepository repository,
  ) {
    _adminPermission();
    return _repositoryConfig({
      'action': 'saveModuleRepository',
      'repository': repository.toJson(),
    });
  }

  @override
  Future<List<ModuleRepository>> saveModuleRepositories(
    List<ModuleRepository> repositories,
  ) {
    _adminPermission();
    return _saveModuleRepositories(repositories);
  }

  Future<List<ModuleRepository>> _saveModuleRepositories(
    List<ModuleRepository> repositories, {
    bool verifiedBackup = false,
  }) => _repositoryConfig({
    'action': 'saveModuleRepositories',
    'repositories': [
      for (final repository in repositories) repository.toJson(),
    ],
  }, verifiedBackup: verifiedBackup);

  ModuleRepositoryBackup get moduleRepositoryBackup => (
    load: () => _repositoryConfig({
      'action': 'moduleRepositories',
    }, verifiedBackup: true),
    save: (repositories) async {
      await _saveModuleRepositories(repositories, verifiedBackup: true);
    },
  );

  @override
  Future<List<ModuleRepository>> deleteModuleRepository(String id) {
    _adminPermission();
    return _repositoryConfig({
      'action': 'deleteModuleRepository',
      'repositoryId': id,
    });
  }

  @override
  Future<ModuleRepositoryProbe> testModuleRepository(String url) async {
    _adminPermission();
    return ModuleRepositoryProbe.fromJson(
      await _call({'action': 'testModuleRepository', 'url': url}),
    );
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
    _adminPermission();
    return SourceModule.fromJson(
      await _call({
        'action': 'prepareModule',
        'file': file,
        'url': url,
        'source': indexed,
        'bundled': bundled,
        if (lowPower?.call() == true) 'lowPower': true,
        if (repositoryId.isNotEmpty) 'repositoryId': repositoryId,
        if (repositoryUrl.isNotEmpty) 'repositoryUrl': repositoryUrl,
        if (version.isNotEmpty) 'version': version,
      }, timeout: const Duration(seconds: 190)),
    );
  }

  @override
  Future<List<ModuleBundleItem>> prepareModuleBundle(String file) async {
    _adminPermission();
    final result = await _call({'action': 'prepareModuleBundle', 'file': file});
    return [
      for (final row in result['items'] as List? ?? const [])
        ModuleBundleItem.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<void> discardModulePackages(List<String> tokens) async {
    if (tokens.isEmpty) return;
    final response = await _request({
      'action': 'discardModulePackages',
      'tokens': tokens,
    }).timeout(const Duration(seconds: 10));
    if (response['ok'] != true) throw AppFailure.fromNative(response);
  }

  @override
  Future<String> installModule(String token, {String? restoreId}) async {
    _adminPermission();
    final result = await _call({
      'action': 'installModule',
      'token': token,
      'source': ?restoreId,
    });
    _installSources(result['sources']);
    return result['source'] as String;
  }

  @override
  Future<void> uninstallModule(String id) async {
    _adminPermission();
    final result = await _call({'action': 'uninstallModule', 'source': id});
    _installSources(result['sources']);
  }

  bool get _canManageMissingDownloads {
    final store = access;
    return store != null &&
        !store.locked &&
        store.profile.admin &&
        store.canDownload;
  }

  @override
  Map<String, int> missingSourceDownloads() =>
      _canManageMissingDownloads ? _missingDownloads : const {};

  @override
  Future<void> removeMissingDownloads(String source, int count) async {
    if (!_canManageMissingDownloads) {
      throw AppFailure(tr('当前用户没有此操作权限'));
    }
    if (count <= 0 || _missingDownloads[source] != count) {
      throw AppFailure(tr('站源或下载任务已变化，请刷新后重试'));
    }
    try {
      await _call({
        'action': 'removeMissingDownloads',
        'source': source,
        'expectedCount': count,
      });
    } finally {
      notifyDownloadsChanged();
    }
  }

  @override
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {
    final store = access;
    if (store != null &&
        !store.locked &&
        (source.isNotEmpty
            ? store.isIncognito(source)
            : store.incognitoBrowse == 'all')) {
      return;
    }
    debugPrint('[Diary] [Video] $message');
    try {
      await _call({
        'action': 'recordVideoDiagnostic',
        'message': message,
        if (source.isNotEmpty) 'source': source,
      });
    } catch (_) {
      DiaryService.add('[Video] $message');
      DiaryService.add('[Video] 写入诊断文件失败');
    }
  }

  @override
  Future<void> initialize() async {
    final (directory, cache, external) = await (
      getApplicationSupportDirectory(),
      getApplicationCacheDirectory(),
      Platform.isAndroid
          ? getExternalStorageDirectory()
          : Future<Directory?>.value(),
    ).wait;
    if (!background) {
      DiaryService.nativeLogPath = path.join(directory.path, 'logs', 'app.log');
    }
    final build = await _call({
      'action': 'initialize',
      'directory': directory.path,
      'cache': cache.path,
      if (external != null) 'downloads': path.join(external.path, 'downloads'),
    });
    _initialized = true;
    _installSources(build['sources']);
    if (!background) await BackgroundDownloads.prepare(this);
    if (!background) {
      SystemProxyMonitor.start((value) async {
        await _call({'action': 'updateSystemProxy', 'systemProxy': value});
      });
    }
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    final result = await _read('categories-$source', {
      'action': 'categories',
      'source': source,
      'force': force,
    });
    final items = [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
    return result['includeAll'] == false
        ? CatalogCategories(items, includeAll: false)
        : items;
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
  }) async => CatalogPage.fromJson(
    await _read(
      switch ((query.isEmpty, lane.isEmpty)) {
        (false, _) => 'catalog-$source-search',
        (true, true) => 'catalog-$source',
        (true, false) => 'catalog-$source-$lane',
      },
      {
        'action': 'catalog',
        'source': source,
        'page': page,
        'query': query,
        'category': category,
        if (filters.isNotEmpty) 'filters': filters,
        if (transient) 'transient': true,
        'force': force,
      },
      timeout: timeout,
      search: query.isNotEmpty,
      scope: searchScope,
    ),
  );
  @override
  Future<CatalogPage> cached(
    String source, {
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
  }) async => CatalogPage.fromJson(
    await _call({
      'action': 'cached',
      'source': source,
      'category': category,
      if (filters.isNotEmpty) 'filters': filters,
      if (transient) 'transient': true,
    }),
  );
  _CoverScope _coverScope(Drama drama) {
    final store = access;
    return (
      store: store,
      user: store?.profileEpoch,
      cache: _coverGeneration,
      incognito:
          store != null && !store.locked && store.isIncognito(drama.source),
    );
  }

  bool _allowsCover(Drama drama) {
    final store = access;
    return SourceSite.isAvailable(drama.source) &&
        (store == null || !store.locked && store.allowsSource(drama.source));
  }

  void _validateCoverScope(Drama drama, _CoverScope scope) {
    _authorize(drama.source);
    final current = _coverScope(drama);
    if (current.store != scope.store || current.user != scope.user) {
      throw AppFailure(tr('用户已切换，请重新操作'));
    }
    if (current != scope) throw AppFailure(tr('海报暂不可用'));
  }

  @override
  bool coverCached(Drama drama) {
    if (!_allowsCover(drama)) return false;
    final key = '${drama.id}\u0000${drama.cover}';
    return _coverScope(drama).incognito
        ? _touchMemoryCover(key) != null
        : _fileCovers.containsKey(key);
  }

  @override
  String? knownCover(Drama drama) =>
      !_allowsCover(drama) || _coverScope(drama).incognito
      ? null
      : _fileCovers['${drama.id}\u0000${drama.cover}']?.path;

  @override
  CoverAsset? cachedCover(Drama drama) {
    if (!_allowsCover(drama)) return null;
    final key = '${drama.id}\u0000${drama.cover}';
    return _coverScope(drama).incognito
        ? _touchMemoryCover(key)
        : _fileCovers[key];
  }

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) async {
    _authorize(drama.source);
    final key = '${drama.id}\u0000${drama.cover}';
    final scope = _coverScope(drama);
    if (force) return _loadCover(drama, key, scope, force: true);
    final requestKey = (scope, drama.source, key);
    final request = _coverRequests[requestKey] ??= _loadCover(
      drama,
      key,
      scope,
      force: false,
    );
    try {
      final asset = await request;
      _validateCoverScope(drama, scope);
      return asset;
    } finally {
      if (identical(_coverRequests[requestKey], request)) {
        _coverRequests.remove(requestKey);
      }
    }
  }

  Future<CoverAsset> _loadCover(
    Drama drama,
    String key,
    _CoverScope scope, {
    required bool force,
  }) async {
    if (!force) {
      if (scope.incognito) {
        final known = _touchMemoryCover(key);
        if (known != null) return known;
      } else {
        final known = _fileCovers[key];
        if (known != null) {
          final exists = await File(known.path!).exists();
          _validateCoverScope(drama, scope);
          if (exists) return _fileCovers[key] ?? known;
          if (identical(_fileCovers[key], known)) _fileCovers.remove(key);
        }
      }
    }
    final result = await _call({
      'action': 'cover',
      'drama': drama.toJson(),
      'force': force,
    });
    _validateCoverScope(drama, scope);
    if (decodeNativeBytes(result['bytes']) case final bytes?) {
      return _rememberMemoryCover(key, bytes);
    }
    Future<Map<String, dynamic>> prepare() {
      _validateCoverScope(drama, scope);
      return _call({'action': 'prepareCover', 'drama': drama.toJson()});
    }

    if (result['memory'] == true && result['heic'] == true) {
      final bytes = await _coverDecoder.convertToBytes(prepare);
      _validateCoverScope(drama, scope);
      return _rememberMemoryCover(key, bytes);
    }
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(tr('海报暂不可用'));
    if (result['heic'] != true) {
      return _rememberCover(key, file);
    }
    final converted = await _coverDecoder.convert(file, prepare, force: force);
    _validateCoverScope(drama, scope);
    return _rememberCover(key, converted);
  }

  CoverAsset _rememberCover(String key, String path) {
    final asset = CoverAsset.file(path, revision: Object());
    _fileCovers.remove(key);
    _fileCovers[key] = asset;
    if (_fileCovers.length > 2000) _fileCovers.remove(_fileCovers.keys.first);
    return asset;
  }

  static CoverAsset? _touchMemoryCover(String key) {
    final asset = _memoryCovers.remove(key);
    if (asset != null) _memoryCovers[key] = asset;
    return asset;
  }

  CoverAsset _rememberMemoryCover(String key, Uint8List bytes) {
    final previous = _memoryCovers.remove(key);
    if (previous != null) _memoryCoverBytes -= previous.bytes?.length ?? 0;
    final asset = CoverAsset.memory(bytes, revision: Object());
    if (bytes.length > _maxMemoryCoverBytes) return asset;
    while (_memoryCoverBytes + bytes.length > _maxMemoryCoverBytes &&
        _memoryCovers.isNotEmpty) {
      final oldestKey = _memoryCovers.keys.first;
      final oldest = _memoryCovers.remove(oldestKey);
      _memoryCoverBytes -= oldest?.bytes?.length ?? 0;
    }
    _memoryCovers[key] = asset;
    _memoryCoverBytes += bytes.length;
    return asset;
  }

  @override
  Future<DramaDetail> detail(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async => DramaDetail.fromJson(
    await _read(scope.isEmpty ? 'detail' : 'detail-$scope', {
      'action': 'detail',
      'drama': drama.toJson(),
      'force': force,
    }),
  );

  @override
  Future<List<DramaSeason>> seasons(
    Drama drama, {
    bool force = false,
    String scope = '',
  }) async {
    if (!SourceSite.byId(drama.source).seasons) return const [];
    final result = await _read(scope.isEmpty ? 'seasons' : 'seasons-$scope', {
      'action': 'seasons',
      'drama': drama.toJson(),
      'force': force,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'sequence': ++_playbackSequence,
    }),
  );
  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'fallback',
          'session': current.session,
          'sequence': ++_playbackSequence,
        }),
      );
  @override
  Future<PlaybackPlan> switchRoute(PlaybackPlan current, int index) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'switchRoute',
          'session': current.session,
          'index': index,
          'sequence': ++_playbackSequence,
        }),
      );

  @override
  Future<List<SourceHealth>> checkSourceHealth(List<String> ids) async {
    final store = access;
    final requested = ids.toSet();
    final sources = store == null
        ? requested.toList()
        : [
            for (final site in SourceSite.allValues)
              if (!store.locked &&
                  (store.canBrowse || store.profile.admin) &&
                  store.profile.allows(site.id) &&
                  store.sourceEnabled(site.id) &&
                  (requested.isEmpty || requested.contains(site.id)))
                site.id,
          ];
    if (store != null && sources.isEmpty) return const [];
    final data = await _call({
      'action': 'checkSourceHealth',
      'sourceIds': sources,
    });
    return [
      for (final item in (data['items'] as List? ?? []).whereType<Map>())
        SourceHealth.fromJson(item),
    ];
  }

  @override
  Future<void> cancelPlayback() async {
    await _call({'action': 'cancelPlayback', 'sequence': ++_playbackSequence});
  }

  @override
  bool get supportsDownloads => access?.canDownload ?? true;

  @override
  Future<List<DownloadJob>> downloads() async {
    final result = await _call({
      'action': 'downloads',
      'since': _downloadCache.$1,
      if (_canManageMissingDownloads) 'includeMissing': true,
    });
    _missingDownloads = _canManageMissingDownloads && result['missing'] is Map
        ? Map<String, int>.unmodifiable(result['missing'] as Map)
        : const {};
    if (result['jobs'] case final List jobs) {
      _downloadCache = (
        result['fingerprint'] as String? ?? '',
        jobs
            .whereType<Map>()
            .map(
              (value) => DownloadJob.fromJson(Map<String, dynamic>.from(value)),
            )
            .toList(),
      );
    }
    final visible = _downloadCache.$2.where((job) {
      final source = job.drama.source;
      return access?.allowsSource(source) ?? SourceSite.isAvailable(source);
    }).toList();
    final previous = _visibleDownloads;
    if (visible.length == previous.length &&
        visible.indexed.every(
          (entry) => identical(entry.$2, previous[entry.$1]),
        )) {
      return previous;
    }
    return _visibleDownloads = List.unmodifiable(visible);
  }

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await _prepareDownloadTransfer();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await _prepareDownloadTransfer();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'force': true,
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    if (ids.isEmpty || ids.length > 500) {
      throw AppFailure(tr('每批请选择 1 至 500 个任务'));
    }
    final visible = (await downloads()).map((job) => job.id).toSet();
    if (ids.any((id) => !visible.contains(id))) {
      throw AppFailure(tr('部分任务已删除或当前用户无权操作，请刷新'));
    }
    if (command == 'resume') await _prepareDownloadTransfer();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = DownloadBatchResult.fromJson(
      await _call({
        'action': 'controlDownloadBatch',
        'command': command,
        'jobIds': ids,
      }),
    );
    notifyDownloadsChanged();
    return result;
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    _downloadPermission();
    if (command == 'resume' || command == 'resumeAll') {
      final epoch = access?.profileEpoch;
      await _prepareDownloadTransfer();
      if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    }
    if (access != null && !access!.profile.admin) {
      final visible = await downloads();
      if (command == 'pauseAll' || command == 'resumeAll') {
        var changed = false;
        try {
          for (final job in visible.where(
            (job) => command == 'pauseAll' ? job.active : job.resumable,
          )) {
            await _call({
              'action': 'controlDownloads',
              'command': command == 'pauseAll' ? 'pause' : 'resume',
              'jobId': job.id,
            });
            changed = true;
          }
        } finally {
          if (changed) notifyDownloadsChanged();
        }
        return;
      }
      if (!visible.any((job) => job.id == id)) {
        throw AppFailure(tr('当前用户没有此下载任务权限'));
      }
    }
    await _call({
      'action': 'controlDownloads',
      'command': command,
      'jobId': id,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    final result = await _call({'action': 'beginConversion', 'jobId': id});
    return (
      input: result['input'] as String? ?? '',
      key: result['key'] as String? ?? '',
      output: result['output'] as String? ?? '',
      direct: result['direct'] == true,
    );
  }

  @override
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {
    await _call({
      'action': 'finishConversion',
      'jobId': id,
      'command': result,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async {
    final result = await _call({
      'action': 'cacheDownloadDanmaku',
      'jobId': id,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
    return intValue(result['count']);
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'localPlayback',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'force': true,
      'sequence': ++_playbackSequence,
    }),
  );

  @override
  Future<void> release(String session) async {
    if (session.isEmpty) {
      return;
    }
    try {
      await _call({'action': 'release', 'session': session});
    } catch (_) {}
  }
}

class NativeStorePersistence
    implements LocalStorePersistence, IncrementalStorePersistence {
  const NativeStorePersistence(this.repository);

  final NativeRepository repository;

  @override
  Future<bool> exists() async =>
      (await _run(repository.storeAction('exists')))['exists'] == true;

  Future<Map<String, dynamic>> _run(Future<Map<String, dynamic>> action) async {
    try {
      return await action;
    } on AppFailure catch (failure) {
      if (failure.code == 'store_corrupt') {
        throw FormatException(failure.message);
      }
      throw FileSystemException(failure.message);
    }
  }

  @override
  Future<Object?> read(String name, {void Function()? onFallback}) async {
    final result = await _run(repository.storeAction('read', file: name));
    if (result['fallback'] == true) onFallback?.call();
    return result['value'];
  }

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) async {
    await _run(
      repository.storeAction('write', file: name, value: value, flush: flush),
    );
  }

  Future<void> _patch(
    String name,
    Map<String, Object?> patch,
    bool flush,
  ) async {
    await _run(
      repository.storeAction('patch', file: name, patch: patch, flush: flush),
    );
  }

  @override
  Future<void> patchLibrary(
    String directory, {
    HistoryDelta? history,
    FavoritesDelta? favorites,
    Map<String, dynamic>? syncMeta,
  }) async {
    await _run(
      repository.storeAction(
        'patchLibrary',
        directory: directory,
        files: {
          if (history != null) 'history.json': _historyPatch(history),
          if (favorites != null) 'favorites.json': _favoritesPatch(favorites),
          'syncMeta.json': ?syncMeta,
        },
      ),
    );
  }

  Map<String, Object?> _historyPatch(HistoryDelta delta) => {
    if (delta.upsert.isNotEmpty) 'upsert': delta.upsert,
    if (delta.deleteIds.isNotEmpty) 'deleteIds': delta.deleteIds.toList(),
    if (delta.clear) 'clear': true,
    'maxEntries': delta.maxEntries,
  };

  Map<String, Object?> _favoritesPatch(FavoritesDelta delta) => {
    if (delta.upsertDramas.isNotEmpty) 'upsertDramas': delta.upsertDramas,
    if (delta.upsertStates.isNotEmpty) 'upsertStates': delta.upsertStates,
    if (delta.deleteIds.isNotEmpty) 'deleteIds': delta.deleteIds.toList(),
  };

  @override
  Future<void> patchHistory(
    String name, {
    List<Map<String, dynamic>> upsert = const [],
    Set<String> deleteIds = const {},
    bool clear = false,
    int maxEntries = 300,
    bool flush = true,
  }) => _patch(
    name,
    _historyPatch((
      upsert: upsert,
      deleteIds: deleteIds,
      clear: clear,
      maxEntries: maxEntries,
    )),
    flush,
  );

  @override
  Future<void> patchFavorites(
    String name, {
    List<Map<String, dynamic>> upsertDramas = const [],
    Map<String, Map<String, dynamic>> upsertStates = const {},
    Set<String> deleteIds = const {},
    bool clear = false,
    bool flush = true,
  }) => _patch(name, {
    ..._favoritesPatch((
      upsertDramas: upsertDramas,
      upsertStates: upsertStates,
      deleteIds: deleteIds,
    )),
    if (clear) 'clear': true,
  }, flush);

  @override
  Future<void> quarantine(String name) async {
    await _run(repository.storeAction('quarantine', file: name));
  }

  @override
  Future<void> replaceAll(Map<String, Object?> files) async {
    await _run(repository.storeAction('replaceAll', files: files));
  }

  @override
  Future<void> remove(String directory) async {
    await _run(repository.storeAction('remove', directory: directory));
  }

  @override
  Future<Map<String, String>> dump() async {
    final result = await _run(repository.storeAction('dump'));
    return result.map((key, value) => MapEntry(key, '$value'));
  }
}
