import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../local_store.dart';
import '../../webdav_sync.dart';
import '../../webdav_sync_data.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'lan_webdav_dialog.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

class WebDavCard extends StatefulWidget {
  const WebDavCard({super.key, required this.store});

  final LocalStore store;

  @override
  State<WebDavCard> createState() => _WebDavCardState();
}

class _WebDavCardState extends State<WebDavCard> {
  var _opening = false;
  var _overwriting = false;

  bool _busy(WebDavSyncController controller) =>
      controller.syncing || _opening || _overwriting;
  bool _current(int epoch) =>
      mounted && widget.store.profileEpoch == epoch && !widget.store.locked;

  Future<void> _loadCredential(
    BuildContext context,
    WebDavSyncController controller,
  ) async {
    try {
      await controller.ensureCredentialLoaded();
    } catch (failure) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('读取原密码失败，请重新输入密码或清除配置：{0}', ['$failure']))),
        );
      }
    }
  }

  Future<void> _openEditor(
    BuildContext context,
    WebDavSyncController controller, {
    bool fromLan = false,
  }) async {
    if (_busy(controller) ||
        !widget.store.profile.admin ||
        widget.store.locked) {
      return;
    }
    final epoch = widget.store.profileEpoch;
    setState(() => _opening = true);
    try {
      if (controller.configured) await _loadCredential(context, controller);
      if (!context.mounted || !_current(epoch) || !widget.store.profile.admin) {
        return;
      }
      WebDavConfig? draft;
      if (fromLan) {
        draft = await showLanWebDavDialog(context, initial: controller.config);
        if (draft == null ||
            !context.mounted ||
            !_current(epoch) ||
            !widget.store.profile.admin) {
          return;
        }
      }
      final result = await showDialog<_ConfigResult>(
        context: context,
        animationStyle: cineDialogAnimation(context),
        builder: (_) => _WebDavConfigDialog(
          controller: controller,
          initial: draft ?? controller.config,
          hasExisting: controller.configured,
          fromLan: fromLan,
        ),
      );
      if (result == null ||
          !context.mounted ||
          !_current(epoch) ||
          !widget.store.profile.admin ||
          controller.syncing) {
        return;
      }
      final messenger = ScaffoldMessenger.of(context);
      if (result.cleared) {
        await controller.clearConfig();
        if (!_current(epoch)) return;
        messenger.showSnackBar(SnackBar(content: Text(tr('已清除 WebDAV 配置'))));
        return;
      }
      final config = result.config!;
      await controller.saveConfig(config);
      if (config.autoSync && context.mounted && _current(epoch)) {
        try {
          final sync = await controller.syncNow();
          if (context.mounted && _current(epoch)) {
            messenger.showSnackBar(SnackBar(content: Text(sync.message)));
          }
        } catch (failure) {
          if (context.mounted && _current(epoch)) {
            messenger.showSnackBar(
              SnackBar(content: Text(tr('配置已保存，但首次同步失败：{0}', [failure]))),
            );
          }
        }
      } else if (context.mounted && _current(epoch)) {
        messenger.showSnackBar(SnackBar(content: Text(tr('WebDAV 配置已保存'))));
      }
    } catch (failure) {
      if (context.mounted && _current(epoch)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _setAutoSync(WebDavSyncController controller, bool value) async {
    if (_busy(controller) ||
        widget.store.locked ||
        !widget.store.profile.admin) {
      return;
    }
    setState(() => _opening = true);
    try {
      await saveSetting(context, () => controller.setAutoSync(value));
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _syncNow(
    BuildContext context,
    WebDavSyncController controller,
  ) async {
    if (_busy(controller) || widget.store.locked) return;
    final epoch = widget.store.profileEpoch;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await controller.syncNow();
      if (context.mounted && _current(epoch)) {
        messenger.showSnackBar(SnackBar(content: Text(result.message)));
      }
    } catch (failure) {
      if (context.mounted && _current(epoch)) {
        messenger.showSnackBar(SnackBar(content: Text('$failure')));
      }
    }
  }

  Future<void> _overwrite(
    BuildContext context,
    WebDavSyncController controller,
  ) async {
    if (_busy(controller) || widget.store.locked) return;
    final epoch = widget.store.profileEpoch;
    setState(() => _overwriting = true);
    try {
      final choice = await showOptionDialog<String>(
        context,
        title: tr('选择覆盖方向'),
        options: {'push': tr('用本机覆盖云端'), 'pull': tr('用云端覆盖本机')},
        selected: null,
      );
      if (choice == null ||
          !context.mounted ||
          !_current(epoch) ||
          controller.syncing) {
        return;
      }
      final push = choice == 'push';
      final title = push ? tr('用本机覆盖云端？') : tr('用云端覆盖本机？');
      final message = push
          ? tr('将使用当前用户本机的追剧、更新状态、观看记录和搜索历史直接替换云端文件，其他设备未合并的改动会被覆盖。')
          : tr('将使用云端文件直接替换当前用户本机的追剧、更新状态、观看记录和搜索历史，本机未同步的改动会丢失。');
      final action = push ? tr('覆盖云端') : tr('覆盖本机');
      final confirmed = await showCineConfirm(
        context,
        title: title,
        message: message,
        action: action,
        danger: true,
      );
      if (!confirmed ||
          !context.mounted ||
          !_current(epoch) ||
          controller.syncing) {
        return;
      }
      final messenger = ScaffoldMessenger.of(context);
      if (push) {
        await controller.pushOverwrite();
        if (context.mounted && _current(epoch)) {
          messenger.showSnackBar(SnackBar(content: Text(tr('已用本机记录覆盖云端'))));
        }
      } else {
        await controller.pullOverwrite();
        if (context.mounted && _current(epoch)) {
          messenger.showSnackBar(SnackBar(content: Text(tr('已用云端记录覆盖本机'))));
        }
      }
    } catch (failure) {
      if (context.mounted && _current(epoch)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted) setState(() => _overwriting = false);
    }
  }

  String _syncSubtitle(WebDavSyncController controller) {
    if (controller.syncing) return tr('正在双向合并同步…');
    if (controller.lastError case final error?) {
      return tr('上次失败：{0}', [error]);
    }
    if (controller.lastSyncAt case final time?) {
      return tr('上次同步：{0}', [_formatTime(time)]);
    }
    return tr('点击立即与云端双向合并追剧、观看记录与搜索历史');
  }

  String _formatTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inSeconds < 60 && !diff.isNegative) return tr('刚刚');
    if (diff.inMinutes < 60 && !diff.isNegative) {
      return tr('{0} 分钟前', [diff.inMinutes]);
    }
    String two(int value) => value.toString().padLeft(2, '0');
    final hm = '${two(time.hour)}:${two(time.minute)}';
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return tr('今天 {0}', [hm]);
    }
    return '${time.year}-${two(time.month)}-${two(time.day)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context).webDavSync;
    if (controller == null) return const SizedBox.shrink();
    final admin = widget.store.profile.admin;
    final cine = useCineUi(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final configured = controller.configured;
        final busy = _busy(controller);
        return SettingsCard(
          children: [
            SettingsTile(
              title: tr('WebDAV 云同步'),
              icon: cine ? Icons.cloud_sync_outlined : null,
              subtitle: !admin
                  ? adminOnly
                  : cine && controller.syncing
                  ? tr('正在双向合并同步…')
                  : configured
                  ? controller.config.displayLocation
                  : tr('同步追剧、更新状态、观看记录与搜索历史，多端自动双向合并'),
              value: configured ? tr('已配置') : tr('未配置'),
              enabled: admin && !busy,
              onTap: () => _openEditor(context, controller),
            ),
            SettingsTile(
              title: tr('局域网扫码配置'),
              icon: cine ? Icons.qr_code_rounded : null,
              subtitle: !admin
                  ? adminOnly
                  : cine && controller.syncing
                  ? tr('正在双向合并同步…')
                  : tr('同一局域网下用手机或电脑扫码填写服务器与密码，适合电视端'),
              enabled: admin && !busy,
              onTap: () => _openEditor(context, controller, fromLan: true),
            ),
            if (configured) ...[
              SwitchTile(
                title: tr('自动同步'),
                subtitle: admin ? tr('启动、切回前台以及追剧和播放进度变化时自动双向合并') : adminOnly,
                value: controller.config.autoSync,
                onChanged: admin && !busy
                    ? (value) => _setAutoSync(controller, value)
                    : null,
              ),
              SettingsTile(
                title: tr('立即同步'),
                subtitle: _syncSubtitle(controller),
                trailing: controller.syncing
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                enabled: !busy,
                onTap: () => _syncNow(context, controller),
              ),
              SettingsTile(
                title: tr('覆盖同步'),
                subtitle: cine && controller.syncing
                    ? tr('正在双向合并同步…')
                    : tr('用本机直接覆盖云端，或用云端直接覆盖本机'),
                enabled: !busy,
                onTap: () => _overwrite(context, controller),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _ConfigResult {
  const _ConfigResult({this.config, this.cleared = false});

  final WebDavConfig? config;
  final bool cleared;
}

class _WebDavConfigDialog extends StatefulWidget {
  const _WebDavConfigDialog({
    required this.controller,
    required this.initial,
    required this.hasExisting,
    required this.fromLan,
  });

  final WebDavSyncController controller;
  final WebDavConfig initial;
  final bool hasExisting;
  final bool fromLan;

  @override
  State<_WebDavConfigDialog> createState() => _WebDavConfigDialogState();
}

class _WebDavConfigDialogState extends State<_WebDavConfigDialog> {
  late final _url = TextEditingController(text: widget.initial.url);
  late final _directory = TextEditingController(
    text: widget.initial.directory.isEmpty && !widget.initial.configured
        ? appSlug
        : widget.initial.directory,
  );
  late final _username = TextEditingController(text: widget.initial.username);
  late final _password = TextEditingController(text: widget.initial.password);
  late var _syncHistory = widget.initial.syncHistory;
  late var _syncFollows = widget.initial.syncFollows;
  late var _syncPreferences = widget.initial.syncPreferences;
  late var _syncSources = widget.initial.syncSources;
  late var _syncChannels = widget.initial.syncChannels;
  var _testing = false;
  String? _status;
  var _statusError = false;

  @override
  void dispose() {
    _url.dispose();
    _directory.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  WebDavConfig _draft() => WebDavConfig(
    url: _url.text.trim(),
    directory: _directory.text.trim(),
    username: _username.text.trim(),
    password: _password.text,
    autoSync: widget.initial.autoSync,
    syncHistory: _syncHistory,
    syncFollows: _syncFollows,
    syncPreferences: _syncPreferences,
    syncSources: _syncSources,
    syncChannels: _syncChannels,
  );

  Future<void> _test() async {
    if (_testing) return;
    final config = _draft();
    try {
      config.validate();
    } on FormatException catch (error) {
      setState(() {
        _status = error.message;
        _statusError = true;
      });
      return;
    }
    setState(() {
      _testing = true;
      _status = tr('正在测试连接…');
      _statusError = false;
    });
    try {
      await widget.controller.testConnection(config);
      if (!mounted) return;
      setState(() {
        _status = tr('连接成功，远程目录可用');
        _statusError = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _status = '$failure';
        _statusError = true;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    final config = _draft();
    try {
      config.validate();
    } on FormatException catch (error) {
      setState(() {
        _status = error.message;
        _statusError = true;
      });
      return;
    }
    Navigator.pop(context, _ConfigResult(config: config));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cine = useCineUi(context);
    final title = widget.fromLan ? tr('确认局域网收到的配置') : tr('WebDAV 服务器配置');
    final test = _testing ? tr('测试中…') : tr('测试连接');
    final canClear = widget.hasExisting && !widget.fromLan;
    void cancel() => Navigator.pop(context);
    void clear() => Navigator.pop(context, const _ConfigResult(cleared: true));
    InputDecoration field(String label, String hint) => cine
        ? cineFieldDecoration(context, label: label, hint: hint)
        : InputDecoration(labelText: label, hintText: hint);
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        FormTextField(
          controller: _url,
          url: true,
          enabled: !_testing,
          autofocus: !widget.fromLan,
          decoration: field(tr('服务器地址'), 'https://dav.jianguoyun.com/dav/'),
        ),
        FormTextField(
          controller: _directory,
          enabled: !_testing,
          decoration: field(tr('远程目录'), appSlug),
        ),
        FormTextField(
          controller: _username,
          enabled: !_testing,
          decoration: field(tr('用户名'), tr('选填')),
        ),
        FormTextField(
          controller: _password,
          obscure: true,
          enabled: !_testing,
          decoration: field(tr('密码 / 应用密码'), tr('选填，仅保存在本机')),
        ),
        Text(tr('选择同步内容'), style: Theme.of(context).textTheme.titleSmall),
        CheckboxListTile(
          title: Text(tr('观看历史与删除记录')),
          value: _syncHistory,
          onChanged: _testing
              ? null
              : (value) => setState(() => _syncHistory = value ?? true),
          contentPadding: EdgeInsets.zero,
        ),
        CheckboxListTile(
          title: Text(tr('追剧收藏与搜索历史')),
          value: _syncFollows,
          onChanged: _testing
              ? null
              : (value) => setState(() => _syncFollows = value ?? true),
          contentPadding: EdgeInsets.zero,
        ),
        CheckboxListTile(
          title: Text(tr('播放、弹幕与下载偏好')),
          value: _syncPreferences,
          onChanged: _testing
              ? null
              : (value) => setState(() => _syncPreferences = value ?? true),
          contentPadding: EdgeInsets.zero,
        ),
        CheckboxListTile(
          title: Text(tr('频道分组、偏好与收藏')),
          value: _syncChannels,
          onChanged: _testing
              ? null
              : (value) => setState(() => _syncChannels = value ?? true),
        ),
        CheckboxListTile(
          title: Text(tr('站源排序、分组与订阅')),
          subtitle: Text(tr('不包含账号、密码或授权凭据')),
          value: _syncSources,
          onChanged: _testing
              ? null
              : (value) => setState(() => _syncSources = value ?? true),
          contentPadding: EdgeInsets.zero,
        ),
        if (_status case final message?)
          if (cine)
            Semantics(
              liveRegion: true,
              child: CineNotice(message: message, warning: _statusError),
            )
          else
            Text(
              message,
              style: TextStyle(
                color: _statusError ? colors.error : colors.primary,
                fontSize: 13,
              ),
            ),
      ],
    );
    return PopScope(
      canPop: !_testing,
      child: cine
          ? CineDialogPanel(
              title: title,
              body: body,
              scrollActions: true,
              actions: [
                if (canClear)
                  CineActionPill(
                    label: tr('清除'),
                    danger: true,
                    onPressed: _testing ? null : clear,
                  ),
                CineFilterPill(label: test, onPressed: _testing ? null : _test),
                CineFilterPill(
                  label: tr('取消'),
                  onPressed: _testing ? null : cancel,
                ),
                CineActionPill(
                  autofocus: widget.fromLan,
                  label: tr('保存'),
                  onPressed: _testing ? null : _save,
                ),
              ],
            )
          : AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(child: body),
              ),
              actions: [
                if (canClear)
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      onPressed: _testing ? null : clear,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.error,
                      ),
                      child: Text(tr('清除')),
                    ),
                  ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _testing ? null : _test,
                    child: Text(test),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _testing ? null : cancel,
                    child: Text(tr('取消')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: FilledButton(
                    autofocus: widget.fromLan,
                    onPressed: _testing ? null : _save,
                    child: Text(tr('保存')),
                  ),
                ),
              ],
            ),
    );
  }
}
