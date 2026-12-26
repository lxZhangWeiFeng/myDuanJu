import 'dart:io';

import 'package:flutter/material.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_install_queue.dart';
import '../../module_updates.dart';
import '../../source_modules.dart';
import '../android/components/cine_cards.dart';
import '../android/components/cine_collection.dart';
import '../app_scope.dart';
import '../settings/backup_progress.dart';
import '../theme/android_design.dart';
import '../widgets/focus_ring.dart';

Future<String?> applyModuleInstall(
  AppRepository repository,
  LocalStore store,
  SourceModule module, {
  bool enable = true,
  bool restoring = false,
}) async {
  final id = await repository.installModule(
    module.token,
    restoreId: restoring ? module.id : null,
  );
  if (!restoring && enable && !module.installed) {
    await store.setSourceEnabled(id, true);
  }
  return initializeEnabledModule(repository, store, id);
}

Future<String?> initializeEnabledModule(
  AppRepository repository,
  LocalStore store,
  String id,
) async {
  final epoch = store.profileEpoch;
  bool enabled() =>
      store.profileEpoch == epoch &&
      !store.locked &&
      store.profile.admin &&
      store.sourceEnabled(id);
  if (!enabled()) return null;
  final site = SourceSite.byId(id);
  if (site.devices) {
    try {
      if (!await repository.sourceDevices(id) &&
          enabled() &&
          !await repository.sourceDevices(id, register: true)) {
        throw AppFailure(tr('设备注册未完成'));
      }
    } catch (failure) {
      return tr('{0} 已安装，但{1}；下次打开应用时会再次注册', [site.name, failure]);
    }
  }
  if (site.account && enabled()) {
    try {
      final account = await repository.sourceAccount(id);
      if (account.guest && !account.loggedIn && enabled()) {
        final result = await repository.ensureGuestSourceAccount(id);
        if (!result.loggedIn) {
          throw AppFailure(tr('游客账号注册未完成'));
        }
      }
    } catch (failure) {
      return tr('{0} 已安装，但{1}；稍后可在模块页手动登录', [site.name, failure]);
    }
  }
  return null;
}

Future<bool> configurePythonModuleRuntime(
  BuildContext context,
  AppRepository repository, {
  required bool Function() canContinue,
  ValueChanged<String?>? onProgress,
  ValueChanged<PythonRuntimeInfo>? onStatus,
}) async {
  if (!context.mounted || !canContinue()) return false;
  if (Platform.isIOS) throw AppFailure(tr('当前环境不支持 Python 站源'));
  final info = await repository.pythonRuntime();
  if (!context.mounted || !canContinue()) return false;
  onStatus?.call(info);
  if (info.installed) return true;
  final result = await changePythonModuleRuntime(
    context,
    repository,
    info,
    canContinue: canContinue,
    onProgress: onProgress,
  );
  if (result == null || !context.mounted || !canContinue()) return false;
  onStatus?.call(result);
  return result.installed;
}

Future<PythonRuntimeInfo?> changePythonModuleRuntime(
  BuildContext context,
  AppRepository repository,
  PythonRuntimeInfo info, {
  required bool Function() canContinue,
  ValueChanged<String?>? onProgress,
}) async {
  if (!context.mounted || !canContinue()) return null;
  final size = (info.bytes / (1024 * 1024)).toStringAsFixed(1);
  final title = info.installed ? tr('删除 Python 运行环境？') : tr('下载 Python 运行环境？');
  final message = info.installed
      ? tr('删除 Python {0} 可释放约 {1} MiB。已安装的站源会保留，兼容的站源可在重新下载后继续使用。', [
          info.version,
          size,
        ])
      : tr(
          '将从 GitHub 下载 Python {0}，约 {1} MiB，所有 Python 站源共用。仅支持部分 Spider 脚本，请只导入可信文件。',
          [info.version, size],
        );
  final action = info.installed ? tr('删除') : tr('下载');
  final accepted = isAndroidUi(context)
      ? await showCineConfirm(
          context,
          title: title,
          message: message,
          action: action,
          danger: info.installed,
        )
      : await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(child: Text(message)),
            actions: [
              FocusRing(
                radius: 20,
                child: TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(tr('取消')),
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(action),
                ),
              ),
            ],
          ),
        );
  if (accepted != true || !context.mounted || !canContinue()) return null;
  final progress = info.installed ? tr('正在删除运行环境…') : tr('正在下载并校验运行环境…');
  if (onProgress == null) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(progress)));
  }
  onProgress?.call(progress);
  try {
    final result = await repository.pythonRuntime(
      command: info.installed ? 'remove' : 'install',
    );
    return context.mounted && canContinue() ? result : null;
  } finally {
    if (context.mounted) onProgress?.call(null);
  }
}

Future<({int succeeded, int failed, String message})> installIndexedModules(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
  List<ModuleIndexEntry> entries, {
  bool enable = true,
  bool restoring = false,
  String? verb,
  Map<String, SourceModule>? prepared,
  bool Function()? canContinue,
}) async {
  final failures = <String>[];
  final notices = <String>[];
  var succeeded = 0;
  if (!context.mounted) return (succeeded: 0, failed: 0, message: '');
  final epoch = store.profileEpoch;
  bool allowed() =>
      context.mounted &&
      store.profileEpoch == epoch &&
      !store.locked &&
      store.profile.admin &&
      (canContinue?.call() ?? true);
  await runModuleInstallQueue(
    repository,
    entries,
    canContinue: allowed,
    prepared: prepared,
    serial: AppScope.maybeOf(context)?.lowPower == true,
    ensurePython: () =>
        configurePythonModuleRuntime(context, repository, canContinue: allowed),
    onFailure: (entry, failure) =>
        failures.add(tr('{0}：{1}', [entry.name, failure])),
    install: (entry, module) async {
      if (module.adult && !entry.adult) {
        failures.add(tr('{0} 实际为限制级，与索引标注不符，请单独确认安装。', [entry.name]));
        return false;
      }
      final warning = await applyModuleInstall(
        repository,
        store,
        module,
        enable: enable,
        restoring: restoring,
      );
      succeeded++;
      if (warning != null) notices.add(warning);
      if (module.pythonCompatibility?.hasUnavailable == true) {
        notices.add(tr('{0} 有不可用的导入，请到 PY 沙箱检查。', [module.name]));
      }
      return true;
    },
  );
  final message = succeeded == 0 && failures.isNotEmpty
      ? tr('站源{0}失败：{1}', [verb ?? tr('安装'), failures.join(tr('；'))])
      : [
          tr('已{0} {1} 个站源', [verb ?? tr('安装'), succeeded]),
          if (failures.isNotEmpty)
            tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
          ...notices,
        ].join(tr('，'));
  return (succeeded: succeeded, failed: failures.length, message: message);
}

Future<void> offerRestoredModules(
  BuildContext context,
  LocalStore store, {
  bool force = false,
  ({List<String> ids, BackupPackages? packages})? selected,
}) async {
  if (!store.profile.admin || store.locked) return;
  final messenger = ScaffoldMessenger.of(context);
  final packages = selected == null
      ? store.restoredPackages
      : selected.packages;
  if (selected == null && store.hasPendingModuleRepositories) {
    messenger.showSnackBar(
      SnackBar(content: Text(tr('用户数据已恢复，订阅源尚未保存，下次启动时将自动重试。'))),
    );
    if (packages == null) return;
  }
  final wanted = selected?.ids ?? store.restoredModules;
  void noMissingModules() {
    if (selected != null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('备份中没有需要安装的站源'))));
    }
  }

  if (wanted.isEmpty) {
    noMissingModules();
    return;
  }
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  bool allowed() =>
      store.profileEpoch == epoch && store.profile.admin && !store.locked;
  bool current() =>
      allowed() && (selected != null || store.restoredModules == wanted);

  void retry(String message, List<String> remaining) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: tr('重试'),
          onPressed: () {
            if (context.mounted && allowed()) {
              offerRestoredModules(
                context,
                store,
                force: true,
                selected: selected == null
                    ? null
                    : (ids: remaining, packages: null),
              );
            }
          },
        ),
      ),
    );
  }

  final List<ModuleIndexEntry> entries;
  var unknown = const <String>[];
  var syncFailed = false;
  if (packages != null) {
    entries = [
      for (final module in packages.modules.values)
        ModuleIndexEntry(
          id: module.id,
          name: module.name,
          version: module.version,
          adult: module.adult,
          runtime: module.runtime,
          repositoryName: tr('本地备份'),
        ),
    ];
  } else {
    try {
      final installed = await runBackupTask(
        context,
        tr('正在检查本机站源…'),
        () async => {
          for (final module in await repository.modules()) module.id,
        },
      );
      if (!context.mounted || !current()) return;
      final missing = [
        for (final id in wanted)
          if (!installed.contains(id)) id,
      ];
      if (missing.isEmpty) {
        if (selected == null) store.takeRestoredModules();
        noMissingModules();
        return;
      }
      final index = await runBackupTask(
        context,
        tr('正在从订阅源查找站源…'),
        () => repository.moduleIndex(force: force),
      );
      syncFailed = index.repositories.any(
        (repo) => repo.active && repo.lastError.isNotEmpty,
      );
      final latest = latestModuleEntries(index.entries);
      entries = [for (final id in missing) ?latest[id]];
      unknown = [
        for (final id in missing)
          if (!latest.containsKey(id)) id,
      ];
    } catch (failure) {
      if (context.mounted && current()) {
        retry(tr('无法读取模块仓库，备份里的模块未安装：{0}', [failure]), wanted);
      }
      return;
    }
  }
  if (!context.mounted || !current()) return;
  final needsRetry = syncFailed && unknown.isNotEmpty;
  final syncMessage = tr('部分订阅源同步失败，暂时无法确认 {0} 个模块是否可用。', [unknown.length]);
  if (entries.isEmpty) {
    if (needsRetry) {
      retry(tr('订阅源同步失败，已保留 {0} 个待安装模块，请重试。', [unknown.length]), unknown);
    } else {
      if (selected == null) store.takeRestoredModules();
      messenger.showSnackBar(
        SnackBar(
          content: Text(tr('备份里的 {0} 个模块不在仓库里，需要手动安装。', [unknown.length])),
        ),
      );
    }
    return;
  }
  final accepted = await showDialog<bool>(
    context: context,
    builder: (_) => BatchInstallDialog(
      entries: entries,
      title: tr('安装备份里的模块？'),
      message: [
        selected != null
            ? tr('将补装 {0} 个站源，保留本机已有站源和当前开关设置。', [entries.length])
            : tr('备份里有 {0} 个模块本机还没有安装，安装后按备份里的站源开关启用。', [entries.length]),
        if (packages != null) tr('将直接安装备份中的脚本，请仅安装信任来源的模块。'),
        if (needsRetry)
          syncMessage
        else if (unknown.isNotEmpty)
          tr('另有 {0} 个模块不在仓库里，需要手动安装。', [unknown.length]),
      ].join(''),
    ),
  );
  if (!context.mounted || !current()) return;
  if (selected == null) {
    store.takeRestoredModules(keep: needsRetry ? unknown : const []);
  }
  final consumed = selected == null ? packages : null;
  if (accepted != true) {
    await consumed?.discard();
    if (needsRetry) retry(syncMessage, unknown);
    return;
  }
  final result = await runBackupTask(
    context,
    tr('正在安装 {0} 个模块', [entries.length]),
    () => installIndexedModules(
      context,
      repository,
      store,
      entries,
      prepared: packages?.modules,
      restoring: true,
      canContinue: allowed,
    ),
  ).whenComplete(() async => consumed?.discard());
  if (context.mounted && allowed()) {
    if (needsRetry) {
      retry('${result.message}\n$syncMessage', unknown);
    } else {
      messenger.showSnackBar(SnackBar(content: Text(result.message)));
    }
  }
}

class BatchInstallDialog extends StatelessWidget {
  const BatchInstallDialog({
    super.key,
    required this.entries,
    required this.title,
    required this.message,
    this.update = false,
  });
  final List<ModuleIndexEntry> entries;
  final String title;
  final String message;
  final bool update;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final adult = entries.where((entry) => entry.adult).length;
    final body = SizedBox(
      width: 470,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .55,
        ),
        child: ListView.separated(
          primary: false,
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: entries.length + 1,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Text(message),
                  if (adult > 0)
                    Text(
                      tr('包含 {0} 个限制级站源。', [adult]),
                      style: TextStyle(color: colors.error),
                    ),
                  Text(
                    update
                        ? tr('各站源可访问的域名和功能，更新后可在「已安装」里查看。')
                        : tr('各站源可访问的域名和功能，安装后可在「已安装」里查看。'),
                  ),
                  Text(
                    update ? tr('更新失败的会跳过，完成后提示结果。') : tr('安装失败的会跳过，完成后提示结果。'),
                  ),
                ],
              );
            }
            final entry = entries[index - 1];
            return Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${entry.name} · ${entry.version}'),
                      if (entry.repositoryLabel.isNotEmpty)
                        Text(tr('来源：{0}', [entry.repositoryLabel])),
                      if (entry.repositoryUrl.isNotEmpty)
                        Text(
                          entry.repositoryUrl,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (entry.isPython) const Text('Python'),
                    ],
                  ),
                ),
                if (entry.adult)
                  Text(tr('限制级'), style: TextStyle(color: colors.error)),
              ],
            );
          },
        ),
      ),
    );
    if (isAndroidUi(context)) {
      return CineDialogPanel(
        title: title,
        body: body,
        scrollable: false,
        actions: [
          CineFilterPill(
            label: tr('取消'),
            onPressed: () => Navigator.pop(context, false),
          ),
          CineActionPill(
            label: update ? tr('全部更新') : tr('全部安装'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: body,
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
            child: Text(update ? tr('全部更新') : tr('全部安装')),
          ),
        ),
      ],
    );
  }
}
