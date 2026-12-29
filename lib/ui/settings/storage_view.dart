import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../components/cine_browse.dart';
import '../components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../widgets/copy_feedback.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'data_card.dart';
import 'settings_rows.dart';

String storageSize(int bytes) {
  if (bytes < 0) return tr('暂不可用');
  if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}

class StorageView extends StatefulWidget {
  const StorageView({super.key, required this.store});
  final LocalStore store;

  @override
  State<StorageView> createState() => _StorageViewState();
}

class _StorageViewState extends State<StorageView> {
  Map<String, dynamic>? _info;
  String? _error;
  bool _loaded = false;
  bool _moving = false;
  int _refreshTicket = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _refresh();
  }

  Future<void> _refresh() async {
    if (!widget.store.canDownload) return;
    final ticket = ++_refreshTicket;
    final epoch = widget.store.profileEpoch;
    bool current() =>
        mounted &&
        widget.store.canDownload &&
        epoch == widget.store.profileEpoch &&
        ticket == _refreshTicket;
    try {
      final info = await AppScope.of(context).repository.storage();
      if (current()) {
        setState(() {
          _info = info;
          _error = null;
        });
      }
    } catch (failure) {
      if (current()) setState(() => _error = '$failure');
    }
  }

  Future<String?> _pickParent() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return FilePicker.getDirectoryPath(dialogTitle: tr('选择下载保存位置'));
    }
    final support = await getApplicationSupportDirectory();
    final directories = <String, String>{support.path: tr('应用内部存储')};
    if (Platform.isAndroid) {
      final external = await getExternalStorageDirectories() ?? [];
      for (final (index, directory) in external.indexed) {
        directories[directory.path] = index == 0
            ? tr('设备共享存储（应用目录）')
            : tr('SD 卡 {0}（应用目录）', [index + 1]);
      }
    } else {
      final documents = await getApplicationDocumentsDirectory();
      directories[documents.path] = tr('文件 App 可见目录');
    }
    if (!mounted) return null;
    return showOptionDialog(
      context,
      title: tr('选择下载位置'),
      options: directories,
      selected: null,
    );
  }

  Future<void> _move() => _changeDirectory(_pickParent);

  Future<void> _restore() => _changeDirectory(() async => '');

  Future<void> _changeDirectory(Future<String?> Function() choose) async {
    if (_moving || !widget.store.canDownload || !widget.store.profile.admin) {
      return;
    }
    final epoch = widget.store.profileEpoch;
    setState(() => _moving = true);
    try {
      final parent = await choose();
      if (parent == null ||
          !mounted ||
          widget.store.profileEpoch != epoch ||
          !widget.store.canDownload ||
          !widget.store.profile.admin) {
        return;
      }
      await _migrate(parent, parent.isEmpty ? tr('应用默认目录') : parent);
    } catch (failure) {
      if (mounted && widget.store.profileEpoch == epoch) {
        setState(() => _error = '$failure');
      }
    } finally {
      if (mounted) setState(() => _moving = false);
    }
  }

  Future<void> _migrate(String parent, String destination) async {
    final epoch = widget.store.profileEpoch;
    bool allowed() =>
        mounted &&
        widget.store.profileEpoch == epoch &&
        widget.store.canDownload &&
        widget.store.profile.admin;
    final title = tr('迁移已下载内容？');
    final message = tr(
      '将下载目录里的全部内容迁移到：\n{0}\n\n下载会先暂停，复制成功后清理旧目录。请保证目标有足够空间，并在完成后继续下载。',
      [destination],
    );
    final action = tr('迁移');
    final confirmed = useCineUi(context)
        ? await showCineConfirm(
            context,
            title: title,
            message: message,
            action: action,
          )
        : await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(title),
              content: Text(message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(tr('取消')),
                ),
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(action),
                ),
              ],
            ),
          );
    if (!mounted || confirmed != true || !allowed()) return;
    final repository = AppScope.of(context).repository;
    final closeWork = showSettingsWorkDialog(context, tr('正在迁移，请保持应用运行…'));
    var leftover = (path: '', reason: '');
    String? failed;
    try {
      leftover = await repository.moveDownloads(parent);
    } catch (failure) {
      failed = '$failure';
    } finally {
      closeWork();
    }
    if (!allowed()) return;
    await _refresh();
    if (failed != null && allowed()) setState(() => _error = failed);
    if (!mounted || leftover.path.isEmpty || !allowed()) return;
    final warningTitle = tr('旧下载目录没有删干净');
    final details = tr(
      '下载内容已迁移到新位置，但旧目录没能删除，仍然占用空间：\n{0}\n\n系统报错：{1}\n\n常见原因是文件被其他程序占用、只读或没有权限，处理后请手动删除该文件夹。',
      [leftover.path, leftover.reason],
    );
    await showDialog<void>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => useCineUi(context)
          ? CineDialogPanel(
              title: warningTitle,
              body: SelectableText(details, style: AppDesign.of(context).body),
              actions: [
                CineActionPill(
                  autofocus: true,
                  label: tr('知道了'),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            )
          : AlertDialog(
              title: Text(warningTitle),
              content: SelectableText(details),
              actions: [
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('知道了')),
                ),
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (widget.store.canDownload)
        FadeSwitcher(
          alignment: Alignment.topCenter,
          child: KeyedSubtree(
            key: ValueKey(_info != null ? 'content' : _error ?? 'loading'),
            child: _body(context),
          ),
        ),
      DataCard(store: widget.store, onCleared: _refresh),
    ],
  );

  Widget _body(BuildContext context) {
    final info = _info;
    if (info == null) {
      return _error == null
          ? StatusView.loading()
          : StatusView(
              title: tr('无法读取下载目录'),
              message: _error,
              icon: Icons.folder_off_outlined,
              action: tr('重试'),
              onAction: _refresh,
            );
    }
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final design = useCineUi(context) ? AppDesign.of(context) : null;
    final directory = info['directory'] as String? ?? '';
    final admin = widget.store.profile.admin;
    final isDefault = info['default'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    tr('已使用 {0}', [
                      storageSize((info['bytes'] as num?)?.toInt() ?? 0),
                    ]),
                    style: design == null
                        ? text.headlineSmall
                        : tabular(design.displayTitle),
                  ),
                  Text(
                    tr('剩余 {0} · {1} 个下载文件', [
                      storageSize((info['free'] as num?)?.toInt() ?? -1),
                      info['files'] ?? 0,
                    ]),
                    style:
                        design?.meta ??
                        text.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: tr('当前下载目录'),
              subtitle: directory,
              trailing: FocusRing(
                radius: 999,
                child: IconButton(
                  tooltip: tr('复制路径'),
                  onPressed: () =>
                      copyWithFeedback(context, directory, tr('已复制路径')),
                  icon: const Icon(Icons.copy_rounded),
                ),
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: tr('更改并迁移目录'),
              subtitle: admin ? tr('下载会先暂停，复制成功后清理旧目录') : tr('需要管理员'),
              enabled: admin && !_moving,
              onTap: _moving ? null : _move,
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(
              title: tr('恢复默认下载目录'),
              subtitle: !admin
                  ? tr('需要管理员')
                  : isDefault
                  ? tr('正在使用默认目录')
                  : tr('迁移回应用默认目录'),
              enabled: admin && !isDefault && !_moving,
              onTap: _moving ? null : _restore,
            ),
            const Divider(indent: 16, endIndent: 16),
            SettingsTile(title: tr('刷新用量'), onTap: _refresh),
          ],
        ),
        if (_error case final error?)
          if (design != null)
            CineNotice(message: error, warning: true)
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                error,
                style: text.bodyMedium?.copyWith(color: colors.error),
              ),
            ),
      ],
    );
  }
}
