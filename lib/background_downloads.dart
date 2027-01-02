import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'app_language.dart';
import 'app_device.dart';
import 'download_background_lease.dart';
import 'download_wifi_policy.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'app_build.dart';
import 'models.dart';

@pragma('vm:entry-point')
void downloadServiceEntry() {
  FlutterForegroundTask.setTaskHandler(DownloadTaskHandler());
}

const _languageDataKey = 'language';
const _wifiOnlyDataKey = 'wifiOnly';

class BackgroundDownloads {
  static DownloadBackgroundLease? _iosLease;
  static NativeRepository? _iosRepository;

  static Future<void> syncLanguage(String setting) async {
    if (!Platform.isAndroid) return;
    try {
      await FlutterForegroundTask.saveData(
        key: _languageDataKey,
        value: setting,
      );
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({_languageDataKey: setting});
      }
    } catch (_) {}
  }

  static Future<void> setWifiOnly(bool value) async {
    if (!Platform.isAndroid) return;
    try {
      await FlutterForegroundTask.saveData(key: _wifiOnlyDataKey, value: value);
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({_wifiOnlyDataKey: value});
      }
    } catch (_) {}
  }

  static Future<void> prepare([NativeRepository? owner]) async {
    if (Platform.isIOS) {
      if (owner != null) _iosRepository = owner;
      if (_iosLease != null) return;
      final repository = _iosRepository;
      if (repository == null) return;
      final lease = _iosLease = DownloadBackgroundLease(
        begin: AppDevice.beginBackgroundTask,
        end: AppDevice.endBackgroundTask,
        hasWork: () async =>
            (await repository.downloads()).any(
              (job) => job.active || job.converting,
            ) ||
            await repository.workLease('', '') > 0,
        pause: () => repository.controlDownloads('pauseAll'),
        cancelMedia: () async {
          await Future.wait([
            FFmpegKit.cancel(),
            repository.cancelTelegramSaves(),
          ]);
        },
      );
      AppDevice.handleBackgroundExpiration(() async {
        DiaryService.add('[下载] iOS 后台执行时间即将到期，正在安全暂停下载');
        await lease.expire();
      });
      return;
    }
    if (!Platform.isAndroid) return;
    if (owner?.access case final store?) {
      await setWifiOnly(store.downloadPreferences.wifiOnly);
    }
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'zhenguojian_downloads',
        channelName: tr('{0}下载', [appName]),
        channelDescription: tr('后台下载和媒体处理进度'),
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(2000),
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: false,
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        stopWithTask: false,
      ),
    );
  }

  static Future<void> ensureStarted([NativeRepository? owner]) async {
    if (Platform.isIOS) {
      await prepare(owner);
      final lease = _iosLease;
      if (lease == null || !await lease.start()) {
        throw AppFailure(tr('iOS 未能申请后台执行时间，请保持前台下载后重试'));
      }
      return;
    }
    if (!Platform.isAndroid) return;
    await prepare(owner);
    await syncLanguage(languageSetting);
    if (await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.requestNotificationPermission();
    final result = await FlutterForegroundTask.startService(
      serviceId: 2406,
      serviceTypes: [ForegroundServiceTypes.dataSync],
      notificationTitle: appName,
      notificationText: tr('正在准备后台任务'),
      notificationButtons: [NotificationButton(id: 'pause', text: tr('暂停下载'))],
      callback: downloadServiceEntry,
    );
    if (result is ServiceRequestFailure) {
      DiaryService.add('[Download] 后台下载服务启动失败：${result.error}');
      throw AppFailure(tr('后台下载服务启动失败，请确认已允许通知、系统没有限制本应用后台运行，或保持应用在前台后重试。'));
    }
  }
}

class BackgroundDownloadPolicy extends DownloadWifiPolicy {
  BackgroundDownloadPolicy({super.networkType}) : super(mobile: true);

  int _idle = 0;

  Future<({List<DownloadJob> jobs, bool changed})> poll(
    AppRepository repository, {
    required bool Function() wifiOnly,
  }) async {
    var jobs = await repository.downloads();
    final enabled = wifiOnly();
    final changed = await update(
      wifiOnly: enabled,
      jobs: jobs,
      control: repository.controlDownloadBatch,
      current: () => enabled == wifiOnly(),
    );
    if (changed) jobs = await repository.downloads();
    return (jobs: jobs, changed: changed);
  }

  bool shouldStop({
    required bool active,
    required int work,
    required bool changed,
  }) {
    if (active || work != 0 || hasPausedJobs || changed) {
      _idle = 0;
      return false;
    }
    return ++_idle >= 5;
  }
}

class DownloadTaskHandler extends TaskHandler {
  final repository = NativeRepository(background: true);
  final _wifi = BackgroundDownloadPolicy();
  bool _wifiOnly = false;
  bool _polling = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    final language = await FlutterForegroundTask.getData<String>(
      key: _languageDataKey,
    );
    _wifiOnly =
        await FlutterForegroundTask.getData<bool>(key: _wifiOnlyDataKey) ??
        false;
    applyLanguage(language ?? 'zh');
    await repository.initialize();
    await _update();
  }

  @override
  void onReceiveData(Object data) {
    var changed = false;
    if (data case {_languageDataKey: final String language}) {
      changed = applyLanguage(language) || changed;
    }
    if (data case {_wifiOnlyDataKey: final bool wifiOnly}) {
      _wifiOnly = wifiOnly;
      changed = true;
    }
    if (changed) unawaited(_update());
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(_update());
  }

  Future<void> _update() async {
    if (_polling) return;
    _polling = true;
    try {
      final (:jobs, :changed) = await _wifi.poll(
        repository,
        wifiOnly: () => _wifiOnly,
      );
      final active = jobs.where((job) => job.active).toList();
      final work = await repository.workLease('', '');
      if (_wifi.shouldStop(
        active: active.isNotEmpty,
        work: work,
        changed: changed,
      )) {
        await FlutterForegroundTask.stopService();
        return;
      }
      final bytes = active.fold<int>(0, (total, job) => total + job.bytes);
      final converting = jobs.where((job) => job.converting).length;
      await FlutterForegroundTask.updateService(
        notificationTitle: appName,
        notificationText: _wifi.blocked && _wifi.hasPausedJobs
            ? tr('仅 Wi-Fi 下载已暂停')
            : active.isNotEmpty
            ? tr('{0} 集下载中 · {1} MB', [
                active.length,
                (bytes / 1048576).toStringAsFixed(1),
              ])
            : work > 0 && converting > 0
            ? tr('{0} 集正在处理', [converting])
            : work > 0
            ? tr('正在处理或保存媒体文件')
            : tr('下载已完成或暂停'),
      );
    } catch (_) {
      await FlutterForegroundTask.updateService(
        notificationTitle: appName,
        notificationText: tr('正在等待下载任务'),
      );
    } finally {
      _polling = false;
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id != 'pause') return;
    unawaited(() async {
      try {
        await Future.wait([
          repository.controlDownloads('pauseAll'),
          repository.cancelTelegramSaves(),
        ]);
      } catch (failure) {
        DiaryService.add('[Download] 暂停后台任务失败：$failure');
      }
    }());
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    if (!isTimeout) return;
    try {
      await Future.wait([
        repository.controlDownloads('pauseAll'),
        repository.cancelTelegramSaves(),
        FFmpegKit.cancel(),
      ]);
    } catch (failure) {
      DiaryService.add('[Download] 后台服务停止任务失败：$failure');
    }
  }
}
