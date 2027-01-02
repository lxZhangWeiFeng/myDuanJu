import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'boss_key.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_files.dart';
import 'local_store.dart';
import 'local_store_persistence.dart';
import 'mini_edge_snap.dart';
import 'picture_in_picture.dart';
import 'playback_session.dart';
import 'portable_data.dart';
import 'telegram_image_cache.dart';
import 'ui/app.dart';
import 'ui/channels/channel_video_player.dart';
import 'ui/player/playback_handle.dart';
import 'ui/theme/app_theme.dart';
import 'window_frame.dart';
import 'window_on_top.dart';
import 'windows_data_migration.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final bootstrap = GlobalKey<_AppBootstrapState>();
  Future<void> prepareForExit() async {
    try {
      await Future.wait([
        PlaybackSession.disposeForAppExit(),
        ChannelVideoPlayer.disposeForAppExit(),
      ]);
    } finally {
      await bootstrap.currentState?._flushPendingData();
    }
  }

  if (Platform.isMacOS || Platform.isLinux) {
    AppLifecycleListener(
      onExitRequested: () async {
        await prepareForExit();
        return AppExitResponse.exit;
      },
    );
  }
  if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(AppTheme.systemBars(Brightness.dark));
  }
  if (Platform.isWindows) {
    enablePortableData();
    if (portableDataPath == null) await migrateWindowsData();
    await windowManager.ensureInitialized();
    await rememberWindowFrame(
      rememberMaximized: true,
      beforeClose: prepareForExit,
    );
  }
  if (Platform.isMacOS || Platform.isLinux) {
    await windowManager.ensureInitialized();
    try {
      await windowManager.waitUntilReadyToShow(
        const WindowOptions(
          size: Size(1280, 800),
          minimumSize: desktopMinimumSize,
          center: true,
        ),
        () async {
          if (Platform.isMacOS) await rememberWindowFrame();
          await windowManager.show();
        },
      );
    } catch (_) {}
    if (Platform.isLinux) {
      await _installLinuxExitGuard(prepareForExit);
    }
  }
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await restoreWindowOnTop();
    if (Platform.isWindows || Platform.isMacOS) await restoreBossKey();
    if (Platform.isWindows) await restoreMiniEdgeSnap();
  }
  if (!Platform.isAndroid) ensureMediaKitInitialized();
  final android = Platform.isAndroid;
  final (device, compatibleRendering, power) = await (
    AppDevice.detect(),
    android ? AppDevice.compatibleRendering() : Future.value(false),
    android
        ? AppDevice.playbackPower()
        : Future.value((lowMemory: false, batterySaver: false)),
  ).wait;
  final rendering = android
      ? ', 渲染: ${compatibleRendering ? 'skia' : 'impeller'}'
      : '';
  DiaryService.add(
    '[App] 应用启动，版本: ${device.version}, '
    '平台: ${Platform.operatingSystem}$rendering',
  );
  runApp(
    AppBootstrap(
      key: bootstrap,
      device: device,
      compatibleRendering: compatibleRendering,
      lowPower: power.lowMemory || power.batterySaver,
    ),
  );
}

Future<LocalStorePersistence> _nativeStorePersistence(
  NativeRepository repository,
  LocalFiles legacy,
) async {
  final legacyExists = await legacy.exists();
  if (legacyExists) await _preserveLegacyStore(legacy.root);
  final native = NativeStorePersistence(repository);
  if (legacyExists && !await native.exists()) {
    final dump = await legacy.dump();
    final files = <String, Object?>{};
    for (final entry in dump.entries) {
      if (entry.key.endsWith('.bak') ||
          entry.key.endsWith('.corrupt') ||
          entry.key.endsWith('.tmp') ||
          entry.key == 'store.wal') {
        continue;
      }
      try {
        files[entry.key] = jsonDecode(entry.value);
      } on FormatException {
        final backup = dump['${entry.key}.bak'];
        if (backup == null) return legacy;
        try {
          files[entry.key] = jsonDecode(backup);
        } on FormatException {
          return legacy;
        }
      }
    }
    if (!files.containsKey(LocalFiles.marker)) return legacy;
    if (!await native.exists()) await native.replaceAll(files);
  }
  return native;
}

Future<void> _preserveLegacyStore(Directory source) async {
  final backup = Directory('${source.path}.legacy-backup');
  if (await backup.exists()) return;
  final staging = Directory('${backup.path}.new');
  if (await staging.exists()) await staging.delete(recursive: true);
  await staging.create(recursive: true);
  try {
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final relative = path.relative(entity.path, from: source.path);
      final target = File(path.join(staging.path, relative));
      await target.parent.create(recursive: true);
      await entity.copy(target.path);
    }
    await staging.rename(backup.path);
  } catch (_) {
    await staging.delete(recursive: true).catchError((Object _) => staging);
    rethrow;
  }
}

Future<void> _installLinuxExitGuard(Future<void> Function() beforeClose) async {
  try {
    await windowManager.setPreventClose(true);
    windowManager.addListener(_LinuxExitGuard(beforeClose));
  } catch (_) {}
}

class _LinuxExitGuard with WindowListener {
  _LinuxExitGuard(this.beforeClose);

  final Future<void> Function() beforeClose;
  bool _closing = false;

  @override
  Future<void> onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await beforeClose();
    } finally {
      windowManager.removeListener(this);
      await windowManager.destroy();
    }
  }
}

void configureImageCache(ImageCache cache, {required bool lowPower}) {
  cache
    ..maximumSize = lowPower ? 100 : 200
    ..maximumSizeBytes = (lowPower ? 32 : 64) << 20;
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({
    super.key,
    this.device = const AppDevice(),
    this.compatibleRendering = false,
    this.lowPower = false,
  });
  final AppDevice device;
  final bool compatibleRendering;
  final bool lowPower;
  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap>
    with WidgetsBindingObserver {
  late final repository = NativeRepository(lowPower: () => _lowPower);
  LocalStore? store;
  Object? error;
  late AppDevice device = widget.device;
  late bool _lowPower = widget.lowPower;
  int _powerProbe = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _configureCache();
    _initialize();
  }

  void _configureCache() {
    configureImageCache(
      PaintingBinding.instance.imageCache,
      lowPower: _lowPower,
    );
    TelegramImageCache.configure(lowPower: _lowPower);
  }

  @override
  void didUpdateWidget(AppBootstrap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lowPower != widget.lowPower) {
      _powerProbe++;
      _lowPower = widget.lowPower;
      _configureCache();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    store?.dispose();
    super.dispose();
  }

  Future<void> _flushPendingData() async {
    await Future.wait([
      if (store case final local?)
        local.flushPendingWrites().catchError((Object _) {}),
      repository.flushCatalog().catchError((Object _) {}),
    ]);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    DiaryService.add('[App] 生命周期：${state.name}');
    if (state == AppLifecycleState.resumed) {
      if (Platform.isAndroid) {
        unawaited(_refreshDevice());
        unawaited(_refreshLowPower());
      }
      if (Platform.isAndroid || Platform.isIOS) {
        unawaited(
          repository.resetNetwork(preserveTelegram: true).catchError((
            Object failure,
          ) {
            DiaryService.add('[App] 恢复网络失败：$failure');
          }),
        );
      }
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_flushPendingData());
      if (!Platform.isIOS) return;
      unawaited(
        NativeRepository(
          background: true,
        ).controlDownloads('pauseAll').catchError((Object _) {}),
      );
    }
  }

  Future<void> _refreshDevice() async {
    final detected = await AppDevice.detect(fallback: device);
    if (!mounted ||
        (device.television == detected.television &&
            device.version == detected.version)) {
      return;
    }
    setState(() => device = detected);
  }

  Future<void> _refreshLowPower() async {
    final probe = ++_powerProbe;
    final (:lowMemory, :batterySaver) = await AppDevice.playbackPower();
    final lowPower = lowMemory || batterySaver;
    if (mounted && probe == _powerProbe && lowPower != _lowPower) {
      setState(() => _lowPower = lowPower);
      _configureCache();
    }
  }

  Future<void> _initialize() async {
    setState(() => error = null);
    try {
      final (preferences, support, _, _) = await (
        SharedPreferences.getInstance(),
        getApplicationSupportDirectory(),
        _refreshDevice(),
        repository.initialize(),
      ).wait;
      final legacyPersistence = LocalFiles(
        Directory(path.join(support.path, 'store')),
      );
      final persistence = await _nativeStorePersistence(
        repository,
        legacyPersistence,
      );
      final local = await LocalStore.open(
        preferences,
        persistence,
        moduleBackup: repository.moduleRepositoryBackup,
      );
      if (!mounted) {
        local.dispose();
        return;
      }
      setState(() {
        store = local;
        repository.access = local;
      });
    } catch (failure) {
      if (mounted) setState(() => error = failure);
    }
  }

  @override
  Widget build(BuildContext context) => DuanjuApp(
    repository: repository,
    store: store,
    bootstrapError: error?.toString(),
    onRetry: _initialize,
    television: device.television,
    version: device.version,
    compatibleRendering: widget.compatibleRendering,
    lowPower: _lowPower,
  );
}
