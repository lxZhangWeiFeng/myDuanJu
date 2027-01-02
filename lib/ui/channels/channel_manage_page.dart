import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import 'channel_widgets.dart';

String visibilityTitle(ChannelVisibility value) => switch (value) {
  ChannelVisibility.visible => tr('展示中'),
  ChannelVisibility.hidden => tr('已隐藏'),
  ChannelVisibility.vault => tr('私密区'),
};

Future<void> setChannelVisibility(
  BuildContext context,
  TelegramController controller,
  TelegramChannel channel,
  ChannelVisibility visibility,
) async {
  final store = controller.store;
  final epoch = store.profileEpoch;
  final previous = store.telegram.preference(channel.channelId).visibility;
  if ((visibility == ChannelVisibility.vault ||
          previous == ChannelVisibility.vault) &&
      !await unlockChannelVault(context, store)) {
    return;
  }
  if (!context.mounted || store.profileEpoch != epoch) return;
  await channelAction(context, () async {
    await store.updateChannelPreference(
      channel.channelId,
      (preference) => preference.copyWith(visibility: visibility),
    );
    if (!context.mounted ||
        visibility != ChannelVisibility.hidden ||
        previous == visibility) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr('已隐藏“{0}”', [channelTitle(controller, channel)])),
        action: SnackBarAction(
          label: tr('撤销'),
          onPressed: () => channelAction(context, () async {
            if (store.profileEpoch != epoch) return;
            await store.updateChannelPreference(
              channel.channelId,
              (preference) => preference.copyWith(visibility: previous),
            );
          }),
        ),
      ),
    );
  });
}

Future<void> showChannelSettings(
  BuildContext context,
  TelegramController controller,
  TelegramChannel channel,
) async {
  final epoch = controller.store.profileEpoch;
  if (controller.store.telegram.preference(channel.channelId).visibility ==
          ChannelVisibility.vault &&
      !await unlockChannelVault(context, controller.store)) {
    return;
  }
  if (!context.mounted || epoch != controller.store.profileEpoch) return;
  await showChannelSheet<void>(
    context,
    tr('频道设置'),
    (panel) => [
      ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final store = controller.store;
          final current = controller.channel(channel.channelId);
          if (epoch != store.profileEpoch || current == null) {
            return const SizedBox.shrink();
          }
          final pref = store.telegram.preference(current.channelId);
          Future<void> save(
            ChannelPreference Function(ChannelPreference) update,
          ) => channelAction(context, () async {
            if (epoch != store.profileEpoch) return;
            await store.updateChannelPreference(current.channelId, update);
          });
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: ChannelAvatar(channel: current),
                title: Text(channelTitle(controller, current)),
                subtitle: Text(
                  current.about.isEmpty
                      ? '@${current.username}'
                      : current.about,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ListTile(
                title: Text(tr('展示状态')),
                trailing: DropdownButton<ChannelVisibility>(
                  value: pref.visibility,
                  items: [
                    for (final value in ChannelVisibility.values)
                      DropdownMenuItem(
                        value: value,
                        child: Text(visibilityTitle(value)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setChannelVisibility(context, controller, channel, value);
                    }
                  },
                ),
              ),
              ListTile(
                title: Text(tr('备注别名')),
                subtitle: Text(pref.alias.isEmpty ? channel.title : pref.alias),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () async {
                  final value = await channelInput(
                    context,
                    tr('备注别名'),
                    initial: pref.alias,
                  );
                  if (value != null && context.mounted) {
                    await save(
                      (preference) => preference.copyWith(alias: value.trim()),
                    );
                  }
                },
              ),
              ListTile(
                title: Text(tr('所属分组')),
                trailing: DropdownButton<String>(
                  value:
                      store.telegram.groups.any(
                        (group) => group.id == pref.groupId,
                      )
                      ? pref.groupId
                      : '',
                  items: [
                    DropdownMenuItem(value: '', child: Text(tr('未分组'))),
                    for (final group in store.telegram.groups)
                      DropdownMenuItem(
                        value: group.id,
                        child: Text(group.name),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      save((preference) => preference.copyWith(groupId: value));
                    }
                  },
                ),
              ),
              SwitchListTile(
                title: Text(tr('置顶频道')),
                value: pref.pinned,
                onChanged: (value) =>
                    save((preference) => preference.copyWith(pinned: value)),
              ),
              SwitchListTile(
                title: Text(tr('静音，不计未读')),
                value: pref.muted,
                onChanged: (value) =>
                    save((preference) => preference.copyWith(muted: value)),
              ),
              SwitchListTile(
                title: Text(tr('模糊媒体封面')),
                value: pref.blurMedia,
                onChanged: (value) =>
                    save((preference) => preference.copyWith(blurMedia: value)),
              ),
              SwitchListTile(
                title: Text(tr('自动翻译频道')),
                value: pref.autoTranslate,
                onChanged: (value) => save(
                  (preference) => preference.copyWith(autoTranslate: value),
                ),
              ),
              ListTile(
                title: Text(tr('默认视图')),
                trailing: DropdownButton<ChannelViewMode>(
                  value: pref.defaultView,
                  items: [
                    DropdownMenuItem(
                      value: ChannelViewMode.feed,
                      child: Text(tr('消息流')),
                    ),
                    DropdownMenuItem(
                      value: ChannelViewMode.gallery,
                      child: Text(tr('媒体画廊')),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      save(
                        (preference) => preference.copyWith(defaultView: value),
                      );
                    }
                  },
                ),
              ),
              ListTile(
                title: Text(tr('标记全部已读')),
                leading: const Icon(Icons.done_all),
                enabled: current.topMessageId > 0,
                onTap: current.topMessageId <= 0
                    ? null
                    : () => channelAction(
                        context,
                        () =>
                            controller.markRead(current, current.topMessageId),
                      ),
              ),
              if (store.profile.admin)
                ListTile(
                  title: Text(tr('取消订阅')),
                  subtitle: Text(tr('仅从本应用移除，不会退出 Telegram 频道')),
                  leading: const Icon(Icons.logout),
                  onTap: () async {
                    if (!await channelConfirm(
                          context,
                          tr('取消订阅'),
                          tr('仅从本应用移除「{0}」，不会退出 Telegram 频道', [channel.title]),
                        ) ||
                        !context.mounted) {
                      return;
                    }
                    await channelAction(
                      context,
                      () => controller.unsubscribe(channel),
                    );
                    if (panel.mounted) Navigator.pop(panel);
                  },
                ),
            ],
          );
        },
      ),
    ],
  );
}

Future<void> showChannelQuickActions(
  BuildContext context,
  TelegramController controller,
  TelegramChannel channel,
  VoidCallback onRefresh,
) => showChannelSheet<void>(context, channelTitle(controller, channel), (
  panel,
) {
  final pref = controller.store.telegram.preference(channel.channelId);
  void change(ChannelPreference Function(ChannelPreference) update) {
    Navigator.pop(panel);
    channelAction(
      context,
      () => controller.store.updateChannelPreference(channel.channelId, update),
    );
  }

  return [
    ListTile(
      leading: const Icon(Icons.push_pin_outlined),
      title: Text(tr(pref.pinned ? '取消置顶' : '置顶频道')),
      onTap: () => change(
        (preference) => preference.copyWith(pinned: !preference.pinned),
      ),
    ),
    ListTile(
      leading: const Icon(Icons.visibility_off_outlined),
      title: Text(
        tr(pref.visibility == ChannelVisibility.visible ? '隐藏此频道' : '恢复展示'),
      ),
      onTap: () {
        Navigator.pop(panel);
        setChannelVisibility(
          context,
          controller,
          channel,
          pref.visibility == ChannelVisibility.visible
              ? ChannelVisibility.hidden
              : ChannelVisibility.visible,
        );
      },
    ),
    ListTile(
      leading: const Icon(Icons.volume_off_outlined),
      title: Text(tr(pref.muted ? '取消静音' : '静音频道')),
      onTap: () =>
          change((preference) => preference.copyWith(muted: !preference.muted)),
    ),
    ListTile(
      leading: const Icon(Icons.blur_on),
      title: Text(tr('模糊媒体封面')),
      trailing: Icon(pref.blurMedia ? Icons.check : Icons.blur_off),
      onTap: () => change(
        (preference) => preference.copyWith(blurMedia: !preference.blurMedia),
      ),
    ),
    ListTile(
      leading: const Icon(Icons.tune),
      title: Text(tr('频道设置')),
      onTap: () {
        Navigator.pop(panel);
        showChannelSettings(context, controller, channel);
      },
    ),
    ListTile(
      leading: const Icon(Icons.refresh),
      title: Text(tr('刷新')),
      onTap: () {
        Navigator.pop(panel);
        onRefresh();
      },
    ),
  ];
});

Future<void> showAddChannel(
  BuildContext context,
  TelegramController controller, {
  String initial = '',
}) => showChannelSheet<void>(
  context,
  tr(controller.store.profile.admin ? '添加频道' : '预览频道'),
  (panel) => [
    SizedBox(
      height:
          (MediaQuery.sizeOf(panel).height -
                  MediaQuery.viewInsetsOf(panel).bottom -
                  MediaQuery.paddingOf(panel).vertical -
                  180)
              .clamp(0, 560)
              .toDouble(),
      child: _AddChannelView(controller: controller, initial: initial),
    ),
  ],
);

class _AddChannelView extends StatefulWidget {
  const _AddChannelView({required this.controller, required this.initial});
  final TelegramController controller;
  final String initial;
  @override
  State<_AddChannelView> createState() => _AddChannelViewState();
}

class _AddChannelViewState extends State<_AddChannelView> {
  late final _input = TextEditingController(text: widget.initial);
  final _directorySearch = TextEditingController();
  late final _epoch = widget.controller.store.profileEpoch;
  String _clipboard = '', _group = '', _error = '';
  bool _joining = false,
      _accountMode = false,
      _directoryLoading = false,
      _directoryLoaded = false;
  final _directory = <int, TelegramChannel>{};
  final _selectedChannels = <int>{};
  String _directoryQuery = '', _directoryError = '';
  TelegramDialogCursor? _directoryCursor;
  bool _directoryHasMore = false;
  Object? _directoryToken;
  Object? _previewToken;
  String _previewTarget = '';
  bool get _busy => _joining || _previewToken != null;
  TelegramResolvedChannel? _preview;
  @override
  void initState() {
    super.initState();
    _input.addListener(_inputChanged);
    if (widget.initial.isEmpty) _readClipboard();
  }

  void _inputChanged() => setState(() {
    _previewToken = null;
    _previewTarget = '';
    _preview = null;
    _error = '';
  });

  String _previewError(int id) {
    final store = widget.controller.store;
    if (store.isChannelRestricted(id)) return tr('当前用户不可浏览此频道');
    if (store.telegram.preference(id).visibility == ChannelVisibility.vault &&
        !store.channelVaultUnlocked) {
      return tr('请先解锁私密区');
    }
    return '';
  }

  Future<void> _readClipboard() async {
    await channelAction(context, () async {
      final value =
          (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
      final match = RegExp(
        r'(?:https?://)?(?:t\.me|telegram\.me)/(?:s/|\+|joinchat/)?[A-Za-z0-9_+-]+|@[A-Za-z0-9_]{3,}',
      ).firstMatch(value);
      if (mounted &&
          widget.controller.store.profileEpoch == _epoch &&
          match != null) {
        setState(() => _clipboard = match.group(0)!);
      }
    });
  }

  @override
  void dispose() {
    widget.controller.cancelDirectoryReads();
    _input.dispose();
    _directorySearch.dispose();
    super.dispose();
  }

  void _mode(bool account) {
    setState(() => _accountMode = account);
    if (account && !_directoryLoaded) {
      unawaited(_loadDirectory());
    } else if (!account) {
      _directoryToken = null;
      _directoryLoading = false;
      widget.controller.cancelDirectoryReads();
    }
  }

  Future<void> _loadDirectory() async {
    if (_directoryLoading) return;
    final token = Object();
    setState(() {
      _directoryToken = token;
      _directoryLoading = true;
      _directoryError = '';
    });
    try {
      final result = await widget.controller.loadAccountChannels(
        cursor: _directoryCursor,
      );
      if (!mounted ||
          _directoryToken != token ||
          widget.controller.store.profileEpoch != _epoch) {
        return;
      }
      setState(() {
        for (final channel in result.items) {
          _directory[channel.channelId] = channel;
        }
        _directoryCursor = result.nextCursor;
        _directoryHasMore = result.hasMore;
        _directoryLoaded = true;
      });
    } catch (failure) {
      if (mounted && _directoryToken == token) {
        if (failure is StateError &&
            failure.message == 'Telegram directory read canceled') {
          return;
        }
        setState(() => _directoryError = '$failure');
      }
    } finally {
      if (mounted && _directoryToken == token) {
        setState(() => _directoryLoading = false);
      }
    }
  }

  String get _validGroup =>
      widget.controller.store.telegram.groups.any((group) => group.id == _group)
      ? _group
      : '';

  Future<void> _importDirectory(ChannelVisibility visibility) async {
    if (_joining || _selectedChannels.isEmpty) return;
    setState(() => _joining = true);
    await channelAction(context, () async {
      await widget.controller.subscribeChannels(
        _selectedChannels.map((id) => _directory[id]!),
        visibility: visibility,
        groupId: _validGroup,
      );
      if (mounted && widget.controller.store.profileEpoch == _epoch) {
        Navigator.pop(context);
      }
    });
    if (mounted) setState(() => _joining = false);
  }

  Widget _groupPicker({bool disabled = false}) => DropdownButton<String>(
    value: _validGroup,
    isExpanded: true,
    items: [
      DropdownMenuItem(value: '', child: Text(tr('未分组'))),
      for (final group in widget.controller.store.telegram.groups)
        DropdownMenuItem(value: group.id, child: Text(group.name)),
    ],
    onChanged: disabled
        ? null
        : (value) {
            if (value != null) setState(() => _group = value);
          },
  );

  Widget _accountChannels() {
    final items = _directory.values.where(
      (channel) =>
          channel.title.toLowerCase().contains(_directoryQuery) ||
          channel.username.toLowerCase().contains(_directoryQuery),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        TextField(
          controller: _directorySearch,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: tr('搜索频道'),
          ),
          onChanged: (value) =>
              setState(() => _directoryQuery = value.trim().toLowerCase()),
        ),
        if (_directoryLoading) const LinearProgressIndicator(),
        if (_directoryError.isNotEmpty)
          CineNotice(message: _directoryError, warning: true),
        for (final channel in items)
          Builder(
            builder: (context) {
              final subscribed =
                  widget.controller.store.telegram
                      .preference(channel.channelId)
                      .subscription !=
                  null;
              final blocked = widget.controller.store.isChannelRestricted(
                channel.channelId,
              );
              return CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                secondary: ChannelAvatar(channel: channel, size: 36),
                title: Text(
                  channel.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: subscribed
                    ? Text(tr('已订阅'))
                    : channel.isPrivate
                    ? Text(tr('私有频道'))
                    : null,
                value: _selectedChannels.contains(channel.channelId),
                onChanged: subscribed || blocked || _joining
                    ? null
                    : (value) => setState(() {
                        if (value == true) {
                          _selectedChannels.add(channel.channelId);
                        } else {
                          _selectedChannels.remove(channel.channelId);
                        }
                      }),
              );
            },
          ),
        if (!_directoryLoading && items.isEmpty)
          CineNotice(message: tr('暂无匹配频道')),
        if (!_directoryLoading &&
            (_directoryHasMore ||
                !_directoryLoaded ||
                _directoryError.isNotEmpty))
          TextButton(
            onPressed: _loadDirectory,
            child: Text(tr(_directoryError.isEmpty ? '加载更多' : '重试')),
          ),
        _groupPicker(disabled: _joining),
        CineNotice(message: tr('订阅仅保存在本应用，不会更改 Telegram 的订阅')),
        FilledButton(
          onPressed: _joining || _selectedChannels.isEmpty
              ? null
              : () => _importDirectory(ChannelVisibility.visible),
          child: Text(tr('添加并展示')),
        ),
        OutlinedButton(
          onPressed: _joining || _selectedChannels.isEmpty
              ? null
              : () => _importDirectory(ChannelVisibility.hidden),
          child: Text(tr('添加但默认隐藏')),
        ),
      ],
    );
  }

  Future<void> _resolve() async {
    if (_busy) return;
    final target = _input.text.trim();
    final token = Object();
    setState(() {
      _previewToken = token;
      _error = '';
      _preview = null;
      _previewTarget = '';
    });
    try {
      final result = await widget.controller.resolve(target, private: true);
      if (!mounted ||
          widget.controller.store.profileEpoch != _epoch ||
          _previewToken != token ||
          _input.text.trim() != target) {
        return;
      }
      final blocked = _previewError(result.channel.channelId);
      if (blocked.isNotEmpty) throw StateError(blocked);
      setState(() {
        _preview = result;
        _previewTarget = target;
      });
    } catch (error) {
      if (mounted &&
          _previewToken == token &&
          widget.controller.store.profileEpoch == _epoch) {
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted && _previewToken == token) {
        setState(() => _previewToken = null);
      }
    }
  }

  Future<void> _join(ChannelVisibility visibility) async {
    final preview = _preview;
    if (preview == null ||
        _busy ||
        !widget.controller.store.profile.admin ||
        _previewTarget != _input.text.trim() ||
        _epoch != widget.controller.store.profileEpoch) {
      return;
    }
    final blocked = _previewError(preview.channel.channelId);
    if (blocked.isNotEmpty) {
      setState(() => _error = blocked);
      return;
    }
    final group = _validGroup;
    if (preview.channel.isPrivate && !preview.joined) {
      setState(() => _error = tr('私有频道需要先在 Telegram 中加入，再添加到本应用'));
      return;
    }
    setState(() => _joining = true);
    await channelAction(context, () async {
      await widget.controller.subscribe(
        preview.channel,
        visibility: visibility,
        groupId: group,
      );
      if (mounted && _epoch == widget.controller.store.profileEpoch) {
        Navigator.pop(context);
      }
    });
    if (mounted) setState(() => _joining = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      if (widget.controller.store.profileEpoch != _epoch ||
          !widget.controller.available) {
        return Center(child: Text(tr('当前用户已变更，请重试')));
      }
      final preview = _preview;
      final blocked = preview == null
          ? ''
          : _previewError(preview.channel.channelId);
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (widget.controller.store.profile.admin &&
                widget.controller.status.state == TelegramAuthState.authorized)
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(value: false, label: Text(tr('手动输入'))),
                  ButtonSegment(value: true, label: Text(tr('从账号选择'))),
                ],
                selected: {_accountMode},
                onSelectionChanged: _joining
                    ? null
                    : (values) => _mode(values.single),
              ),
            if (_accountMode)
              _accountChannels()
            else ...[
              TextField(
                controller: _input,
                enabled: !_joining,
                decoration: InputDecoration(
                  labelText: tr('频道用户名或邀请链接'),
                  hintText: '@username / t.me/…',
                ),
                onSubmitted: (_) => _resolve(),
              ),
              if (_clipboard.isNotEmpty)
                TextButton.icon(
                  onPressed: _joining
                      ? null
                      : () {
                          _input.text = _clipboard;
                        },
                  icon: const Icon(Icons.content_paste),
                  label: Text(tr('填入剪贴板频道')),
                ),
              FilledButton(
                onPressed: _busy ? null : _resolve,
                child: Text(tr('预览频道')),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error.isNotEmpty) CineNotice(message: _error, warning: true),
              if (blocked.isNotEmpty)
                CineNotice(message: blocked, warning: true),
              if (preview != null && blocked.isEmpty) ...[
                ListTile(
                  leading: ChannelAvatar(channel: preview.channel),
                  title: Text(preview.channel.title),
                  subtitle: Text(
                    tr('{0} 位订阅者', [preview.channel.participantsCount]),
                  ),
                ),
                Text(preview.channel.about),
                CineNotice(
                  message: tr(
                    preview.channel.channelId > 0 &&
                            (!preview.channel.isPrivate || preview.joined)
                        ? '订阅仅保存在本应用，不会更改 Telegram 的订阅'
                        : '私有频道需要先在 Telegram 中加入，再添加到本应用',
                  ),
                ),
                for (final message in preview.messages.take(3))
                  CineGroupedCard(
                    child: Text(
                      message.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (widget.controller.store.profile.admin) ...[
                  _groupPicker(disabled: _busy),
                  FilledButton(
                    onPressed:
                        _busy ||
                            preview.channel.channelId <= 0 ||
                            preview.channel.isPrivate && !preview.joined
                        ? null
                        : () => _join(ChannelVisibility.visible),
                    child: Text(tr('订阅并展示')),
                  ),
                  OutlinedButton(
                    onPressed:
                        _busy ||
                            preview.channel.channelId <= 0 ||
                            preview.channel.isPrivate && !preview.joined
                        ? null
                        : () => _join(ChannelVisibility.hidden),
                    child: Text(tr('订阅但默认隐藏')),
                  ),
                ],
              ],
            ],
          ],
        ),
      );
    },
  );
}

class ChannelManagePage extends StatefulWidget {
  const ChannelManagePage({
    super.key,
    required this.controller,
    required this.onBrowse,
  });
  final TelegramController controller;
  final ValueChanged<TelegramChannel> onBrowse;
  @override
  State<ChannelManagePage> createState() => _ChannelManagePageState();
}

class _ChannelManagePageState extends State<ChannelManagePage> {
  ChannelVisibility? _visibility = ChannelVisibility.visible;
  String? _group;
  bool _batch = false, _busy = false;
  final _selected = <int>{};
  final _search = TextEditingController();
  late final _epoch = widget.controller.store.profileEpoch;
  TelegramController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    _search.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(channelAction(context, controller.refreshChannelSnapshots));
      }
    });
  }

  void _changed() => setState(() {});
  @override
  void dispose() {
    controller.cancelDirectoryReads();
    _search.dispose();
    super.dispose();
  }

  Future<void> _batchChange(
    ChannelPreference Function(ChannelPreference) change,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    await channelAction(context, () async {
      final store = controller.store;
      if (_epoch != store.profileEpoch) return;
      final ids = _selected.toList();
      if (ids.any(
            (id) =>
                store.telegram.preference(id).visibility ==
                    ChannelVisibility.vault ||
                change(store.telegram.preference(id)).visibility ==
                    ChannelVisibility.vault,
          ) &&
          !await unlockChannelVault(context, store)) {
        return;
      }
      if (!mounted || _epoch != store.profileEpoch) return;
      await store.saveChannelPreferences({
        for (final id in ids) id: change(store.telegram.preference(id)),
      });
      if (mounted) {
        setState(() {
          _selected.clear();
          _batch = false;
        });
      }
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _groups() => showChannelSheet<void>(
    context,
    tr('频道分组'),
    (panel) => [
      ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final group in controller.store.telegram.groups)
              ListTile(
                title: Text(group.name),
                leading: Switch(
                  value: group.visible,
                  onChanged: (visible) => channelAction(
                    context,
                    () => controller.store.setChannelGroupVisible(
                      group.id,
                      visible,
                    ),
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: tr('重命名'),
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () async {
                        final name = await channelInput(
                          context,
                          tr('分组名称'),
                          initial: group.name,
                        );
                        if (name != null &&
                            name.trim().isNotEmpty &&
                            context.mounted) {
                          await channelAction(
                            context,
                            () => controller.store.saveChannelGroup(
                              group.copyWith(name: name.trim()),
                            ),
                          );
                        }
                      },
                    ),
                    IconButton(
                      tooltip: tr('删除分组'),
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        if (await channelConfirm(
                              context,
                              tr('删除分组'),
                              tr('频道会保留并移入未分组'),
                            ) &&
                            context.mounted) {
                          await channelAction(
                            context,
                            () => controller.store.removeChannelGroup(group.id),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ListTile(
              leading: const Icon(Icons.add),
              title: Text(tr('新建分组')),
              onTap: () async {
                final name = await channelInput(context, tr('分组名称'));
                if (name == null || name.trim().isEmpty || !context.mounted) {
                  return;
                }
                await channelAction(
                  context,
                  () => controller.store.saveChannelGroup(
                    ChannelGroup(
                      id: 'g_${DateTime.now().microsecondsSinceEpoch}',
                      name: name.trim(),
                      order: controller.store.telegram.groups.length,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    ],
  );

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    await channelAction(context, () async {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: controller.store.profile.admin
            ? ['json', 'txt']
            : ['json'],
      );
      if (file == null || !mounted || _epoch != controller.store.profileEpoch) {
        return;
      }
      final length = await file.length();
      if (length == null || length > 4 * 1024 * 1024) {
        throw FormatException(tr('频道配置文件过大或无法读取'));
      }
      final content = utf8.decode(await file.readAsBytes());
      if (!mounted || _epoch != controller.store.profileEpoch) return;
      if (content.trimLeft().startsWith('{')) {
        if (!await channelConfirm(
              context,
              tr('导入频道配置'),
              tr('导入将替换当前用户的频道订阅、分组、偏好与收藏'),
            ) ||
            !mounted ||
            _epoch != controller.store.profileEpoch) {
          return;
        }
        await controller.store.importChannels(content);
        if (mounted) channelNotice(context, tr('频道配置已导入'));
      } else {
        if (!controller.store.profile.admin) {
          throw StateError(tr('仅管理员可管理 Telegram 订阅'));
        }
        final targets = content
            .split(RegExp(r'[\r\n]+'))
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toList();
        if (targets.length > 100) throw FormatException(tr('一次最多导入 100 个频道'));
        if (!await channelConfirm(
              context,
              tr('批量订阅频道'),
              tr('将添加 {0} 个本地订阅，默认隐藏，不更改 Telegram 订阅', [targets.length]),
            ) ||
            !mounted) {
          return;
        }
        var subscribed = 0;
        final failures = <String>[];
        for (final target in targets) {
          if (!mounted || _epoch != controller.store.profileEpoch) return;
          try {
            final preview = await controller.resolve(target, private: true);
            if (!mounted || _epoch != controller.store.profileEpoch) return;
            if (preview.channel.isPrivate && !preview.joined) {
              throw StateError(tr('私有频道需要先在 Telegram 中加入，再添加到本应用'));
            }
            await controller.subscribe(
              preview.channel,
              visibility: ChannelVisibility.hidden,
            );
            subscribed++;
          } catch (error) {
            failures.add('$target: $error');
          }
        }
        if (!mounted || _epoch != controller.store.profileEpoch) return;
        await showDialog<void>(
          context: context,
          builder: (panel) => AlertDialog(
            title: Text(tr('批量订阅结果')),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Text(tr('成功 {0}，失败 {1}', [subscribed, failures.length])),
                for (final failure in failures) Text(failure),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(panel),
                child: Text(tr('关闭')),
              ),
            ],
          ),
        );
      }
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _export() => channelAction(context, () async {
    final content = await controller.store.exportChannels();
    final result = await FilePicker.saveFile(
      fileName: 'telegram-channels.json',
      bytes: utf8.encode(content),
      mimeType: 'application/json',
    );
    if (result != null && mounted) channelNotice(context, tr('频道配置已导出'));
  });

  Future<void> _more() async {
    final value = await showCineChoices<String>(
      context,
      title: tr('更多'),
      choices: [
        CineChoice('import', tr('导入频道配置')),
        CineChoice('export', tr('导出频道配置')),
        CineChoice('pin', tr('更改私密区解锁码')),
        CineChoice('lock', tr('锁定私密区')),
      ],
      selected: '',
    );
    if (!mounted || _epoch != controller.store.profileEpoch) return;
    switch (value) {
      case 'import':
        await _import();
      case 'export':
        await _export();
      case 'pin':
        if (!await unlockChannelVault(context, controller.store) || !mounted) {
          return;
        }
        final pin = await channelInput(
          context,
          tr('更改私密区解锁码'),
          secret: true,
          hint: tr('留空则复用用户密码'),
        );
        if (pin != null && mounted && _epoch == controller.store.profileEpoch) {
          await channelAction(
            context,
            () => controller.store.setChannelVaultPin(pin),
          );
        }
      case 'lock':
        controller.store.lockChannelVault();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (_epoch != controller.store.profileEpoch || !controller.available) {
        return Scaffold(
          appBar: AppBar(),
          body: Center(child: Text(tr('当前用户已变更，请重试'))),
        );
      }
      final all = controller.channels;
      final groups = controller.store.telegram.groups;
      final activeGroup =
          _group != null && !groups.any((group) => group.id == _group)
          ? null
          : _group;
      final reorderable =
          !_batch &&
          _visibility == null &&
          _search.text.trim().isEmpty &&
          activeGroup == null;
      final items =
          all.where((channel) {
            final preference = controller.store.telegram.preference(
              channel.channelId,
            );
            return (_visibility == null ||
                    preference.visibility == _visibility) &&
                (activeGroup == null || preference.groupId == activeGroup) &&
                ('${channelTitle(controller, channel)} ${channel.username}')
                    .toLowerCase()
                    .contains(_search.text.toLowerCase());
          }).toList()..sort(
            (a, b) => controller.store.telegram
                .preference(a.channelId)
                .order
                .compareTo(
                  controller.store.telegram.preference(b.channelId).order,
                ),
          );
      final groupRibbon = groups.isEmpty
          ? null
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                spacing: 6,
                children: [
                  CineFilterPill(
                    label: tr('所有分组'),
                    selected: activeGroup == null,
                    onPressed: () => setState(() {
                      _group = null;
                      _selected.clear();
                    }),
                  ),
                  for (final group in groups)
                    CineFilterPill(
                      label: group.name,
                      selected: activeGroup == group.id,
                      icon: group.visible
                          ? Icons.folder_outlined
                          : Icons.folder_off_outlined,
                      onPressed: () => setState(() {
                        _group = group.id;
                        _selected.clear();
                      }),
                      onLongPress: () => channelAction(
                        context,
                        () => controller.store.setChannelGroupVisible(
                          group.id,
                          !group.visible,
                        ),
                      ),
                    ),
                ],
              ),
            );
      return CinePageFrame(
        title: tr('频道管理'),
        back: true,
        count: all.length,
        search: _search,
        searchHint: tr('搜索频道'),
        busy: _busy,
        actions: [
          if (controller.store.profile.admin)
            CineRoundAction(
              label: tr('添加频道'),
              onPressed: () => showAddChannel(context, controller),
              icon: Icons.add,
            ),
          CineRoundAction(
            label: tr('频道分组'),
            onPressed: _groups,
            icon: Icons.folder_outlined,
          ),
          CineRoundAction(
            label: tr('批量管理'),
            selected: _batch,
            onPressed: () => setState(() {
              _batch = !_batch;
              _selected.clear();
            }),
            icon: Icons.checklist,
          ),
          CineRoundAction(
            label: tr('更多'),
            icon: Icons.more_horiz,
            onPressed: _more,
          ),
        ],
        ribbon: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              for (final visibility in [...ChannelVisibility.values, null])
                CineFilterPill(
                  label: visibility == null
                      ? tr('全部')
                      : visibility == ChannelVisibility.vault &&
                            !controller.store.channelVaultUnlocked
                      ? visibilityTitle(visibility)
                      : '${visibilityTitle(visibility)} (${all.where((channel) => controller.store.telegram.preference(channel.channelId).visibility == visibility).length})',
                  icon:
                      visibility == ChannelVisibility.vault &&
                          !controller.store.channelVaultUnlocked
                      ? Icons.lock_outline
                      : null,
                  selected: _visibility == visibility,
                  onPressed: () async {
                    if (visibility == ChannelVisibility.vault &&
                        !await unlockChannelVault(context, controller.store)) {
                      return;
                    }
                    if (mounted) {
                      setState(() {
                        _visibility = visibility;
                        _selected.clear();
                      });
                    }
                  },
                ),
            ],
          ),
        ),
        batch: _batch
            ? CineBatchBar(
                label: tr('已选择 {0} 个频道', [_selected.length]),
                actions: [
                  for (final visibility in ChannelVisibility.values)
                    CineFilterPill(
                      label: visibilityTitle(visibility),
                      onPressed: _busy || _selected.isEmpty
                          ? null
                          : () => _batchChange(
                              (pref) => pref.copyWith(visibility: visibility),
                            ),
                    ),
                  CineFilterPill(
                    label: tr('移入分组'),
                    onPressed: _busy || _selected.isEmpty
                        ? null
                        : () async {
                            final id = await showCineChoices<String>(
                              context,
                              title: tr('所属分组'),
                              choices: [
                                CineChoice('', tr('未分组')),
                                for (final group in groups)
                                  CineChoice(group.id, group.name),
                              ],
                              selected: '',
                            );
                            if (id != null && mounted) {
                              await _batchChange(
                                (pref) => pref.copyWith(groupId: id),
                              );
                            }
                          },
                  ),
                  CineFilterPill(
                    label: tr('静音频道'),
                    onPressed: _busy || _selected.isEmpty
                        ? null
                        : () => _batchChange(
                            (pref) => pref.copyWith(muted: true),
                          ),
                  ),
                  CineFilterPill(
                    label: tr('模糊媒体封面'),
                    onPressed: _busy || _selected.isEmpty
                        ? null
                        : () => _batchChange(
                            (pref) => pref.copyWith(blurMedia: true),
                          ),
                  ),
                ],
              )
            : null,
        body: (context, top, bottom, inset) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (groupRibbon != null)
              Padding(
                padding: EdgeInsets.fromLTRB(inset, top + 8, inset, 0),
                child: groupRibbon,
              ),
            Expanded(
              child: items.isEmpty
                  ? ListView(
                      padding: EdgeInsets.fromLTRB(
                        inset,
                        groupRibbon == null ? top + 20 : 12,
                        inset,
                        bottom,
                      ),
                      children: [CineNotice(message: tr('此列表暂无频道'))],
                    )
                  : ReorderableListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        inset,
                        groupRibbon == null ? top : 0,
                        inset,
                        bottom,
                      ),
                      itemCount: items.length,
                      buildDefaultDragHandles: false,
                      onReorderItem: (from, to) => channelAction(
                        context,
                        () async {
                          if (!reorderable || _busy) return;
                          setState(() => _busy = true);
                          try {
                            items.insert(to, items.removeAt(from));
                            await controller.store.saveChannelPreferences({
                              for (var index = 0; index < items.length; index++)
                                items[index].channelId: controller
                                    .store
                                    .telegram
                                    .preference(items[index].channelId)
                                    .copyWith(order: index),
                            });
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                      ),
                      itemBuilder: (context, index) {
                        final channel = items[index];
                        final pref = controller.store.telegram.preference(
                          channel.channelId,
                        );
                        final group = groups
                            .where((group) => group.id == pref.groupId)
                            .firstOrNull;
                        return Padding(
                          key: ValueKey(channel.channelId),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: CineGroupedCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Row(
                              children: [
                                if (_batch)
                                  Checkbox(
                                    value: _selected.contains(
                                      channel.channelId,
                                    ),
                                    onChanged: (value) => setState(() {
                                      if (value == true) {
                                        _selected.add(channel.channelId);
                                      } else {
                                        _selected.remove(channel.channelId);
                                      }
                                    }),
                                  )
                                else if (reorderable)
                                  ReorderableDragStartListener(
                                    index: index,
                                    child: const Padding(
                                      padding: EdgeInsets.all(8),
                                      child: Icon(Icons.drag_handle),
                                    ),
                                  ),
                                ChannelAvatar(channel: channel, size: 36),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: InkWell(
                                    onTap: () {
                                      Navigator.pop(context);
                                      widget.onBrowse(channel);
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 12,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            channelTitle(controller, channel),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppDesign.of(
                                              context,
                                            ).cardTitle,
                                          ),
                                          Text(
                                            [
                                              channel.isPrivate
                                                  ? tr('私密频道')
                                                  : '@${channel.username}',
                                              if (group != null) group.name,
                                            ].join(' · '),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: tr('置顶频道'),
                                  onPressed: () => channelAction(
                                    context,
                                    () => controller.store
                                        .updateChannelPreference(
                                          channel.channelId,
                                          (preference) => preference.copyWith(
                                            pinned: !preference.pinned,
                                          ),
                                        ),
                                  ),
                                  icon: Icon(
                                    pref.pinned
                                        ? Icons.push_pin
                                        : Icons.push_pin_outlined,
                                  ),
                                ),
                                FocusRing(
                                  radius: 20,
                                  child: Switch(
                                    value:
                                        pref.visibility ==
                                        ChannelVisibility.visible,
                                    onChanged: (visible) =>
                                        setChannelVisibility(
                                          context,
                                          controller,
                                          channel,
                                          visible
                                              ? ChannelVisibility.visible
                                              : ChannelVisibility.hidden,
                                        ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: tr('频道设置'),
                                  onPressed: () => showChannelSettings(
                                    context,
                                    controller,
                                    channel,
                                  ),
                                  icon: const Icon(Icons.more_vert),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      );
    },
  );
}
