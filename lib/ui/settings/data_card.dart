import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../android/components/cine_cards.dart';
import '../android/components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/android_design.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';
import 'storage_view.dart';

class DataCard extends StatefulWidget {
  const DataCard({super.key, required this.store, required this.onCleared});
  final LocalStore store;
  final VoidCallback onCleared;

  @override
  State<DataCard> createState() => _DataCardState();
}

class _DataCardState extends State<DataCard> {
  int? _cacheBytes;
  bool _clearing = false;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _measure();
  }

  Future<void> _measure() async {
    final bytes = await AppScope.of(
      context,
    ).repository.cacheBytes().catchError((Object _) => -1);
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    final messenger = ScaffoldMessenger.of(context);
    await saveSetting(context, () async {
      await AppScope.of(context).repository.clearCache();
      messenger.showSnackBar(SnackBar(content: Text(tr('缓存已清理'))));
    });
    if (!mounted) return;
    setState(() => _clearing = false);
    widget.onCleared();
    await _measure();
  }

  Future<void> _deleteAll() async {
    final title = tr('删除全部数据？');
    final message = tr(
      '将删除所有用户、追剧、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。完成后应用会退出。',
    );
    final action = tr('删除');
    final confirmed = isAndroidUi(context)
        ? await showCineConfirm(
            context,
            title: title,
            message: message,
            action: action,
            danger: true,
          )
        : await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(title),
              content: Text(message),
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
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    ),
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(action),
                  ),
                ),
              ],
            ),
          );
    if (confirmed != true || !mounted) return;
    final store = widget.store;
    if (store.adminProtected &&
        !await showPasswordDialog(
          context,
          title: tr('验证管理员'),
          retryAfter: () => store.passwordRetryAfter,
          onSubmit: store.verifyAdmin,
        )) {
      return;
    }
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final navigator = Navigator.of(context, rootNavigator: true);
    showSettingsWorkDialog(context, tr('正在删除，请保持应用运行…'));
    List<String> leftover;
    try {
      leftover = await store.eraseAll(repository.deleteAllData);
    } catch (failure) {
      navigator.pop();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
      return;
    }
    navigator.pop();
    if (leftover.isEmpty && !Platform.isIOS) exit(0);
    if (!mounted) return;
    final resultTitle = tr('数据已删除');
    final details = [
      if (leftover.isNotEmpty)
        tr('以下文件没能删除，请退出后手动删除：\n{0}', [leftover.join('\n')]),
      if (Platform.isIOS) tr('请从后台划掉应用后重新打开。'),
    ].join('\n\n');
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => PopScope(
        canPop: false,
        child: isAndroidUi(context)
            ? CineDialogPanel(
                title: resultTitle,
                body: SelectableText(
                  details,
                  style: AndroidDesign.of(context).body,
                ),
                actions: [
                  CineActionPill(label: tr('退出应用'), onPressed: () => exit(0)),
                ],
              )
            : AlertDialog(
                title: Text(resultTitle),
                content: SelectableText(details),
                actions: [
                  if (!Platform.isIOS)
                    FilledButton(
                      autofocus: true,
                      onPressed: () => exit(0),
                      child: Text(tr('退出应用')),
                    ),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    final bytes = _cacheBytes;
    final android = isAndroidUi(context);
    final cache = SettingsTile(
      icon: android ? Icons.cleaning_services_outlined : null,
      title: tr('清理缓存'),
      subtitle: android && _clearing
          ? tr('正在处理')
          : [
              if (bytes != null) tr('已用 {0}', [storageSize(bytes)]),
              tr('海报、目录和榜单会重新加载'),
            ].join(' · '),
      enabled: !_clearing,
      onTap: _clearCache,
    );
    final delete = SettingsTile(
      icon: android ? Icons.delete_forever_outlined : null,
      title: tr('删除全部数据'),
      subtitle: admin ? tr('删除用户、记录、设置、模块、缓存和已下载的视频，完成后退出应用') : tr('需要管理员'),
      enabled: admin,
      onTap: _deleteAll,
    );
    if (!android) return SettingsCard(children: [cache, delete]);
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SettingsCard(children: [cache]),
        CineGroupedCard(
          padding: const EdgeInsets.symmetric(vertical: 4),
          borderRadius: BorderRadius.circular(CineRadius.radiusLG),
          borderColor: colors.error,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Semantics(
                  header: true,
                  child: Text(
                    tr('危险操作'),
                    style: AndroidDesign.of(
                      context,
                    ).sectionTitle.copyWith(color: colors.error),
                  ),
                ),
              ),
              delete,
            ],
          ),
        ),
      ],
    );
  }
}
