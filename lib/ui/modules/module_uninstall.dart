import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../android/components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';

typedef UninstallTarget = ({String id, String name});

typedef BatchUninstallResult = ({
  int succeeded,
  int failed,
  List<String> removedIds,
  String message,
});

Future<bool> confirmUninstallSource(
  BuildContext context, {
  required String name,
}) async {
  final title = tr('卸载 {0}？', [name]);
  final message = tr('该站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。');
  if (isAndroidUi(context)) {
    return showCineConfirm(
      context,
      title: title,
      message: message,
      action: tr('卸载'),
      danger: true,
    );
  }
  final colors = Theme.of(context).colorScheme;
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: Motion.reduced(context) ? AnimationStyle.noAnimation : null,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: Text(message),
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
            style: FilledButton.styleFrom(
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('卸载')),
          ),
        ),
      ],
    ),
  );
  return accepted == true;
}

Future<bool> confirmBatchUninstallSources(
  BuildContext context,
  List<UninstallTarget> targets,
) async {
  if (targets.isEmpty) return false;
  if (targets.length == 1) {
    return confirmUninstallSource(context, name: targets.first.name);
  }
  final colors = Theme.of(context).colorScheme;
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: Motion.reduced(context) ? AnimationStyle.noAnimation : null,
    builder: (dialog) => AlertDialog(
      title: Text(tr('卸载 {0} 个站源？', [targets.length])),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(tr('这些站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。')),
            for (final target in targets)
              Text(target.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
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
            style: FilledButton.styleFrom(
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('卸载 ({0})', [targets.length])),
          ),
        ),
      ],
    ),
  );
  return accepted == true;
}

Future<void> uninstallSingleSourceModule(
  AppRepository repository,
  String id,
) async {
  if (repository.supportsDownloads && SourceSite.isAvailable(id)) {
    await repository.controlDownloads('pauseSource', id: id);
  }
  await repository.uninstallModule(id);
}

Future<BatchUninstallResult> uninstallSourceModules(
  AppRepository repository,
  List<UninstallTarget> targets, {
  bool Function()? canContinue,
}) async {
  final removedIds = <String>[];
  final failures = <String>[];
  for (final target in targets) {
    if (canContinue != null && !canContinue()) break;
    try {
      await uninstallSingleSourceModule(repository, target.id);
      removedIds.add(target.id);
    } catch (failure) {
      failures.add(tr('{0}：{1}', [target.name, failure]));
    }
  }
  final succeeded = removedIds.length;
  final String message;
  if (targets.length == 1) {
    final target = targets.first;
    message = succeeded == 1
        ? tr('{0} 已卸载', [target.name])
        : failures.isNotEmpty
        ? tr('站源卸载失败：{0}', [failures.first])
        : tr('已取消卸载');
  } else if (succeeded == 0 && failures.isNotEmpty) {
    message = tr('站源卸载失败：{0}', [failures.join(tr('；'))]);
  } else {
    message = [
      tr('已卸载 {0} 个站源', [succeeded]),
      if (failures.isNotEmpty)
        tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
    ].join(tr('，'));
  }
  return (
    succeeded: succeeded,
    failed: failures.length,
    removedIds: removedIds,
    message: message,
  );
}

Future<BatchUninstallResult?> uninstallSourcesWithConfirm(
  BuildContext context,
  LocalStore store,
  List<SourceSite> sources, {
  ScaffoldMessengerState? messenger,
}) async {
  if (sources.isEmpty || !store.profile.admin || store.locked) return null;
  final epoch = store.profileEpoch;
  final repository = AppScope.of(context).repository;
  final resolvedMessenger = messenger ?? ScaffoldMessenger.maybeOf(context);
  final targets = [for (final site in sources) (id: site.id, name: site.name)];
  final accepted = await confirmBatchUninstallSources(context, targets);
  if (!accepted ||
      !context.mounted ||
      !store.profile.admin ||
      store.locked ||
      store.profileEpoch != epoch) {
    return null;
  }
  final result = await uninstallSourceModules(
    repository,
    targets,
    canContinue: () =>
        store.profile.admin && !store.locked && store.profileEpoch == epoch,
  );
  if ((result.succeeded > 0 || result.failed > 0) &&
      resolvedMessenger != null &&
      resolvedMessenger.mounted) {
    resolvedMessenger.showSnackBar(SnackBar(content: Text(result.message)));
  }
  return result;
}
