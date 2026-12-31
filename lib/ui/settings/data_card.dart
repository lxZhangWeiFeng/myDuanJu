import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../users/password_dialog.dart';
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
  bool _deleting = false;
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
    if (_clearing || _deleting) return;
    setState(() => _clearing = true);
    try {
      final repository = AppScope.of(context).repository;
      final saved = await saveSetting(context, repository.clearCache);
      if (!mounted || !saved) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('缓存已清理'))));
      widget.onCleared();
      if (mounted) await _measure();
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _deleteAll() async {
    if (_deleting || _clearing) return;
    final store = widget.store;
    final epoch = store.profileEpoch;
    bool authorized() =>
        widget.store == store &&
        store.profileEpoch == epoch &&
        store.profile.admin &&
        !store.locked;
    if (!authorized()) return;
    setState(() => _deleting = true);
    try {
      final title = tr('删除全部数据？');
      final message = Platform.isIOS
          ? tr(
              '将删除所有用户、追剧、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。完成后请从后台划掉应用再重新打开。',
            )
          : tr('将删除所有用户、追剧、观看记录、设置、已安装模块、缓存和已下载的视频，无法恢复。已导出到相册的视频保留。完成后应用会退出。');
      final action = tr('删除');
      final confirmed = await showCineConfirm(
        context,
        title: title,
        message: message,
        action: action,
        danger: true,
      );
      if (!confirmed || !mounted || !authorized()) return;
      if (store.adminProtected &&
          !await showPasswordDialog(
            context,
            title: tr('验证管理员'),
            retryAfter: () => store.passwordRetryAfter,
            onSubmit: store.verifyAdmin,
          )) {
        return;
      }
      if (!mounted || !authorized()) return;
      final repository = AppScope.of(context).repository;
      final closeWork = showSettingsWorkDialog(context, tr('正在删除，请保持应用运行…'));
      List<String> leftover;
      try {
        leftover = await store.eraseAll(repository.deleteAllData);
      } catch (failure) {
        closeWork();
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$failure')));
        }
        return;
      }
      closeWork();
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
          child: useCineUi(context)
              ? CineDialogPanel(
                  title: resultTitle,
                  body: SelectableText(
                    details,
                    style: AppDesign.of(context).body,
                  ),
                  actions: [
                    if (!Platform.isIOS)
                      CineActionPill(
                        label: tr('退出应用'),
                        onPressed: () => exit(0),
                      ),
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
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    final bytes = _cacheBytes;
    final cine = useCineUi(context);
    final cache = SettingsTile(
      icon: cine ? Icons.cleaning_services_outlined : null,
      title: tr('清理缓存'),
      subtitle: cine && _clearing
          ? tr('正在处理')
          : [
              if (bytes != null) tr('已用 {0}', [storageSize(bytes)]),
              tr('海报、目录和榜单会重新加载'),
            ].join(' · '),
      enabled: !_clearing && !_deleting,
      onTap: _clearCache,
    );
    final delete = SettingsTile(
      icon: cine ? Icons.delete_forever_outlined : null,
      title: tr('删除全部数据'),
      subtitle: !admin
          ? tr('需要管理员')
          : Platform.isIOS
          ? tr('删除用户、记录、设置、模块、缓存和已下载的视频，完成后请从后台划掉应用再重新打开')
          : tr('删除用户、记录、设置、模块、缓存和已下载的视频，完成后退出应用'),
      enabled: admin && !_deleting && !_clearing,
      onTap: _deleteAll,
    );
    if (!cine) return SettingsCard(children: [cache, delete]);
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
                    style: AppDesign.of(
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
