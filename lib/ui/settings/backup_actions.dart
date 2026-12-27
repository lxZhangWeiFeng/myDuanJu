import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../android/components/cine_collection.dart';
import '../app_scope.dart';
import '../modules/module_bundle_install.dart';
import '../modules/module_install.dart';
import '../theme/android_design.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';
import 'backup_progress.dart';

Future<T> _runFilePicker<T>(Future<T> Function() work) async {
  try {
    return await work();
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
    }
    rethrow;
  }
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) async {
  final repository = AppScope.of(context).repository;
  final epoch = store.profileEpoch;
  final (
    content,
    count,
  ) = await runBackupTask(context, tr('正在整理备份数据…'), () async {
    final List<SourceModule> modules;
    try {
      modules = (await repository.modules())
          .where((module) => module.runtime != 'python')
          .toList();
    } catch (failure) {
      throw StateError(tr('无法读取已安装模块，尚未写出备份文件：{0}', [failure]));
    }
    final content = await store.exportBackup(modules: modules.map((m) => m.id));
    return (content, modules.length);
  });
  if (!context.mounted || epoch != store.profileEpoch) return null;
  Uint8List? archive;
  if (count > 0) {
    try {
      archive = await runBackupTask(
        context,
        tr('正在备份 {0} 个站源…', [count]),
        () async {
          if ((jsonDecode(content)['modules'] as List).length != count) {
            throw AppFailure(tr('备份模块列表无效'));
          }
          return repository.exportBackupArchive(content);
        },
      );
    } catch (failure) {
      if (!context.mounted || epoch != store.profileEpoch) return null;
      final accepted = await _confirm(
        context,
        title: tr('无法备份站源文件'),
        message: tr('{0}。可改为保存 JSON 备份，其中只有站源清单，手动导入的站源需另行保存。', [failure]),
        action: tr('仅导出配置'),
      );
      if (accepted != true) return null;
    }
  }
  if (!context.mounted || epoch != store.profileEpoch || store.locked) {
    return null;
  }
  final date = DateTime.now().toIso8601String().substring(0, 10);
  final extension = archive == null ? 'json' : 'zip';
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName: '$appSlug-backup-$date.$extension',
      bytes: archive ?? utf8.encode(content),
      mimeType: archive == null ? 'application/json' : 'application/zip',
    ),
  );
  if (saved == null) return null;
  return archive == null ? tr('备份已保存') : tr('备份已保存，包含 {0} 个站源', [count]);
}

Future<BackupArchive> _readBackup(
  AppRepository repository,
  PlatformFile file,
) async {
  if (file.name.toLowerCase().endsWith('.zip')) {
    return withPickedZip(file, repository.prepareBackupArchive);
  }
  final size = await file.length();
  if (size == null || size > 8 * 1024 * 1024) {
    throw FormatException(tr('备份文件过大或无法读取'));
  }
  return (content: utf8.decode(await file.readAsBytes()), packages: null);
}

enum _RestoreMode { full, recovery, modules }

Future<String?> restoreBackupFile(BuildContext context, LocalStore store) =>
    _restore(context, store, _RestoreMode.full);

Future<String?> recoverBackupFile(BuildContext context, LocalStore store) =>
    _restore(context, store, _RestoreMode.recovery);

Future<String?> restoreBackupModulesFile(
  BuildContext context,
  LocalStore store,
) => _restore(context, store, _RestoreMode.modules);

Future<String?> _restore(
  BuildContext context,
  LocalStore store,
  _RestoreMode mode,
) async {
  final repository = AppScope.of(context).repository;
  final epoch = store.profileEpoch;
  final file = await _runFilePicker(
    () => FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json', 'zip'],
    ),
  );
  if (file == null || !context.mounted || epoch != store.profileEpoch) {
    return null;
  }
  BackupPackages? pending;
  try {
    final (
      content,
      data,
      ids,
    ) = await runBackupTask(context, tr('正在读取并校验备份…'), () async {
      await WidgetsBinding.instance.endOfFrame;
      try {
        final backup = await _readBackup(repository, file);
        pending = backup.packages;
        if (mode == _RestoreMode.modules) {
          final ids = store.prepareBackupModules(
            backup.content,
            packages: pending,
          );
          return (backup.content, null, ids);
        }
        return (backup.content, store.validateBackup(backup.content), null);
      } on FormatException catch (error) {
        throw AppFailure(error.source == null ? error.message : tr('不支持的备份格式'));
      } on TypeError {
        throw AppFailure(tr('不支持的备份格式'));
      }
    });
    if (!context.mounted || epoch != store.profileEpoch) return null;
    if (data == null) {
      await offerRestoredModules(
        context,
        store,
        selected: (ids: ids!, packages: pending),
      );
      return null;
    }
    final recovery = mode == _RestoreMode.recovery;
    final users = (data['profiles'] as List).length;
    final modules = (data['modules'] as List?)?.length ?? 0;
    final accepted = await _confirm(
      context,
      title: recovery ? tr('从备份恢复用户与记录？') : tr('恢复备份？'),
      message: [
        if (pending != null && modules > 0)
          tr('包含 {0} 个用户和 {1} 个站源的清单与脚本。请仅恢复可信备份。', [users, modules])
        else if (modules > 0)
          tr('包含 {0} 个用户、{1} 个模块。', [users, modules])
        else
          tr('包含 {0} 个用户。', [users]),
        recovery
            ? tr('将使用这份备份替换损坏的用户配置、追剧、观看记录和偏好设置；已下载视频保留。建议先导出原始配置。')
            : tr('将替换本机的用户、追剧、观看记录、偏好设置和站源开关；已下载视频保留。'),
        if (data.containsKey('moduleRepositories'))
          pending == null
              ? tr('将替换本机订阅源。恢复后可从备份中的订阅源安装站源，请仅恢复可信备份。')
              : tr('将替换本机订阅源。'),
        if (pending != null && modules > 0)
          tr('保留本机已有站源。管理员登录后可确认安装缺少的站源。')
        else if (modules > 0)
          tr('恢复后使用备份内的管理员密码登录，并可选择安装本机缺少的模块。')
        else
          tr('恢复后使用备份内的管理员密码登录。'),
      ].join('\n\n'),
      action: recovery ? tr('继续恢复') : tr('恢复'),
    );
    if (accepted != true || !context.mounted || epoch != store.profileEpoch) {
      return null;
    }
    final messenger = ScaffoldMessenger.of(context);
    Future<void> restore([String? pin]) async {
      await runBackupTask(context, tr('正在恢复用户、记录和设置…'), () async {
        await WidgetsBinding.instance.endOfFrame;
        if (!context.mounted || epoch != store.profileEpoch) {
          throw StateError(tr('用户已切换，请重新操作'));
        }
        if (pin == null) {
          await store.importBackup(content, packages: pending);
        } else {
          await store.recoverBackup(content, pin: pin, packages: pending);
        }
        pending = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!messenger.mounted) return;
        final message =
            store.configurationError ??
            [
              tr('已恢复 {0} 个用户的记录和设置。', [users]),
              if (store.restoredPackages case final packages?)
                tr('还有 {0} 个站源待确认安装。', [packages.modules.length]),
              if (store.locked) tr('请使用备份中的管理员账号登录。'),
            ].join();
        messenger.showSnackBar(SnackBar(content: Text(message)));
      });
    }

    if (recovery) {
      await showPasswordDialog(
        context,
        title: tr('验证管理员'),
        helper: tr('原配置或备份中的管理员密码'),
        retryAfter: () => store.passwordRetryAfter,
        onSubmit: restore,
      );
    } else {
      await restore();
    }
    return null;
  } finally {
    await pending?.discard();
  }
}

Future<String?> exportRecoveryFile(LocalStore store) async {
  final content = await store.exportRecoveryData();
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName: '$appSlug-recovery.json',
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'application/json',
    ),
  );
  return saved == null ? null : tr('原始配置已保存');
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) => isAndroidUi(context)
    ? showCineConfirm(context, title: title, message: message, action: action)
    : showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(message)),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context, false),
                child: Text(tr('取消')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(action),
              ),
            ),
          ],
        ),
      );
