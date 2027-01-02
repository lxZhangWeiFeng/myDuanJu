import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import 'channel_manage_page.dart';
import 'channel_timeline_page.dart';
import 'channel_widgets.dart';
import 'telegram_auth_view.dart';

class ChannelsPage extends StatefulWidget {
  const ChannelsPage({super.key, required this.controller});
  final TelegramController controller;

  @override
  State<ChannelsPage> createState() => ChannelsPageState();
}

class ChannelsPageState extends State<ChannelsPage> {
  final _timelines = <int, GlobalKey<ChannelTimelinePageState>>{};
  final _pillKeys = <int, GlobalKey>{};
  final _bucket = PageStorageBucket();
  PageController? _pages;
  String? _pageSignature;
  final _channelSearch = TextEditingController();
  final _messageSearch = TextEditingController();
  int? _selected;
  String? _group;
  bool _snapshotScheduled = false;
  TelegramController get controller => widget.controller;

  void reselect() => _timelines[_selected]?.currentState?.reselect();

  @override
  void dispose() {
    _pages?.dispose();
    _channelSearch.dispose();
    _messageSearch.dispose();
    super.dispose();
  }

  PageController? _pagerFor(List<TelegramChannel> channels, int index) {
    if (channels.isEmpty) {
      final current = _pages;
      _pages = null;
      _pageSignature = null;
      if (current != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => current.dispose());
      }
      return null;
    }
    final signature = channels.map((channel) => channel.channelId).join(',');
    final current = _pages;
    if (current != null && signature == _pageSignature) return current;
    _pageSignature = signature;
    final next = PageController(initialPage: index);
    _pages = next;
    if (current != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => current.dispose());
    }
    return next;
  }

  void _prepareSearchHandoff([int? previous]) {
    _timelines[previous ?? _selected]?.currentState?.prepareSearchHandoff();
    _messageSearch.clear();
  }

  void _select(int id, List<TelegramChannel> channels) {
    final index = channels.indexWhere((channel) => channel.channelId == id);
    if (index < 0) return;
    if (_selected != id) _prepareSearchHandoff();
    setState(() => _selected = id);
    if (_pages?.hasClients ?? false) _pages!.jumpToPage(index);
    _reveal(id);
  }

  void _pageChanged(int index, List<TelegramChannel> channels) {
    final id = channels[index].channelId;
    if (_selected != id) {
      _prepareSearchHandoff();
      setState(() => _selected = id);
    }
    _reveal(id);
  }

  void _reveal(int id) => WidgetsBinding.instance.addPostFrameCallback((_) {
    final target = _pillKeys[id]?.currentContext;
    if (mounted && target != null) {
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: .4,
          duration: const Duration(milliseconds: 220),
        ),
      );
    }
  });

  void _browse(TelegramChannel channel) {
    final channels = controller.channelsFor();
    if (channels.any((item) => item.channelId == channel.channelId)) {
      _select(channel.channelId, channels);
    } else {
      unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ChannelTimelinePage(
              controller: controller,
              channelId: channel.channelId,
            ),
          ),
        ),
      );
    }
  }

  Future<void> _manage() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) =>
          ChannelManagePage(controller: controller, onBrowse: _browse),
    ),
  );

  Widget? _blurAction() {
    final blur = CoverBlurScope.of(context);
    if (blur == null || !blur.enabled) return null;
    return CineRoundAction(
      compact: true,
      icon: blur.mode == CoverBlur.off
          ? Icons.visibility_outlined
          : Icons.visibility_off_outlined,
      label: tr('模糊媒体封面'),
      selected: blur.mode != CoverBlur.off,
      onPressed: blur.onToggle,
    );
  }

  List<Widget> _actions(bool authorized, {bool includeBlur = true}) => [
    if (includeBlur) ?_blurAction(),
    if (authorized) ...[
      CineRoundAction(
        compact: true,
        icon: Icons.add_rounded,
        label: tr('添加频道'),
        onPressed: () => showAddChannel(context, controller),
      ),
      CineRoundAction(
        compact: true,
        icon: Icons.star_outline_rounded,
        label: tr('频道收藏'),
        onPressed: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ChannelTimelinePage(controller: controller),
          ),
        ),
      ),
      CineRoundAction(
        compact: true,
        icon: Icons.tune_rounded,
        label: tr('频道管理'),
        onPressed: _manage,
      ),
    ],
    CineRoundAction(
      compact: true,
      icon: Icons.account_circle_outlined,
      label: tr('Telegram 账号'),
      onPressed: () => showTelegramAccount(context, controller),
    ),
  ];

  String _groupName(TelegramChannel channel) {
    final id = controller.store.telegram.preference(channel.channelId).groupId;
    return controller.store.telegram.groups
            .where((group) => group.id == id)
            .firstOrNull
            ?.name ??
        tr('未分组');
  }

  Future<void> _pick(List<TelegramChannel> channels) async {
    final id = await showCineChoices<int>(
      context,
      title: tr('全部频道'),
      selected: _selected!,
      searchable: true,
      searchHint: tr('搜索频道'),
      choices: [
        for (final channel in channels)
          CineChoice(
            channel.channelId,
            channelTitle(controller, channel),
            group: _groupName(channel),
          ),
      ],
    );
    if (mounted && id != null) _select(id, controller.channelsFor());
  }

  Widget _ribbon(List<TelegramChannel> channels) => Row(
    children: [
      Expanded(
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            colors: [Colors.white, Colors.white, Colors.transparent],
            stops: [0, .92, 1],
          ).createShader(bounds),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(right: 22),
            child: Row(
              spacing: 6,
              children: [
                for (final channel in channels)
                  GestureDetector(
                    key: _pillKeys.putIfAbsent(
                      channel.channelId,
                      GlobalKey.new,
                    ),
                    onLongPress: () =>
                        showChannelSettings(context, controller, channel),
                    onSecondaryTap: () =>
                        showChannelSettings(context, controller, channel),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: CineFilterPill(
                        label: channelTitle(controller, channel),
                        maxLines: 1,
                        selected: channel.channelId == _selected,
                        onPressed: () => _select(channel.channelId, channels),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      CineRoundAction(
        compact: true,
        icon: Icons.apps_rounded,
        label: tr('全部频道'),
        onPressed: () => _pick(channels),
      ),
    ],
  );

  Widget _sidebar(List<TelegramChannel> channels) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final visibleGroups = controller.store.telegram.groups
        .where((group) => group.visible)
        .toList();
    final activeGroup =
        _group != null &&
            _group!.isNotEmpty &&
            !visibleGroups.any((group) => group.id == _group)
        ? null
        : _group;
    final query = _channelSearch.text.trim().toLowerCase();
    final filtered = channels
        .where(
          (channel) =>
              (activeGroup == null ||
                  controller.store.telegram
                          .preference(channel.channelId)
                          .groupId ==
                      activeGroup) &&
              (channelTitle(
                    controller,
                    channel,
                  ).toLowerCase().contains(query) ||
                  channel.username.toLowerCase().contains(query)),
        )
        .toList();
    return Container(
      width: 268,
      decoration: BoxDecoration(
        color: design.surfaceCard,
        border: Border(right: BorderSide(color: design.hairline)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 12, 4),
              child: Text(tr('频道'), style: design.sectionTitle),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: _actions(true, includeBlur: false),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: CineSearchInput(
                controller: _channelSearch,
                hint: tr('搜索频道'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                spacing: 6,
                children: [
                  CineFilterPill(
                    label: tr('全部'),
                    selected: activeGroup == null,
                    onPressed: () => setState(() => _group = null),
                  ),
                  CineFilterPill(
                    label: tr('未分组'),
                    selected: activeGroup == '',
                    onPressed: () => setState(() => _group = ''),
                  ),
                  for (final group in visibleGroups)
                    CineFilterPill(
                      label: group.name,
                      selected: activeGroup == group.id,
                      onPressed: () => setState(() => _group = group.id),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: controller.unreadCount,
                builder: (context, _, child) => ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final channel = filtered[index];
                    final preference = controller.store.telegram.preference(
                      channel.channelId,
                    );
                    final unread =
                        preference.lastReadMessageId < channel.topMessageId
                        ? channel.unreadCount
                        : 0;
                    final selected = channel.channelId == _selected;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: GestureDetector(
                        onSecondaryTap: () =>
                            showChannelSettings(context, controller, channel),
                        child: Material(
                          color: selected
                              ? colors.primary.withValues(alpha: .12)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                          child: ListTile(
                            dense: true,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            leading: ChannelAvatar(channel: channel, size: 36),
                            title: Text(
                              channelTitle(controller, channel),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                if (preference.pinned)
                                  const Icon(Icons.push_pin_rounded, size: 14),
                                if (unread > 0)
                                  Badge(
                                    label: Text(channelCompactCount(unread)),
                                    backgroundColor: preference.muted
                                        ? colors.outline
                                        : colors.primary,
                                  ),
                              ],
                            ),
                            selected: selected,
                            onTap: () => _select(channel.channelId, channels),
                            onLongPress: () => showChannelSettings(
                              context,
                              controller,
                              channel,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _refreshSnapshotsWhenVisible(
    List<TelegramChannel> channels,
    bool authorized,
  ) {
    if (!authorized ||
        channels.isEmpty ||
        !ShellForeground.of(context) ||
        _snapshotScheduled) {
      return;
    }
    final channelIds = channels.map((channel) => channel.channelId).toList();
    if (!controller.hasPendingChannelSnapshots(channelIds: channelIds)) {
      return;
    }
    final epoch = controller.store.profileEpoch;
    _snapshotScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapshotScheduled = false;
      if (!mounted ||
          epoch != controller.store.profileEpoch ||
          !ShellForeground.of(context)) {
        return;
      }
      unawaited(
        channelAction(
          context,
          () => controller.refreshChannelSnapshots(channelIds: channelIds),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final authorized =
          controller.available &&
          controller.status.state == TelegramAuthState.authorized;
      final channels = controller.channelsFor();
      _refreshSnapshotsWhenVisible(channels, authorized);
      var index = channels.indexWhere(
        (channel) => channel.channelId == _selected,
      );
      final previous = _selected;
      if (channels.isNotEmpty) {
        if (index < 0) index = 0;
        _selected = channels[index].channelId;
      } else {
        _selected = null;
      }
      if (previous != null && previous != _selected) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _prepareSearchHandoff(previous);
        });
      }
      final ids = channels.map((channel) => channel.channelId).toSet();
      _timelines.removeWhere((id, _) => !ids.contains(id));
      _pillKeys.removeWhere((id, _) => !ids.contains(id));
      return LayoutBuilder(
        builder: (context, constraints) {
          final wide =
              constraints.maxWidth >= 960 &&
              AppScope.formFactorOf(context) != FormFactor.television;
          final blurAction = _blurAction();
          final pageController = _pagerFor(channels, index);
          return Row(
            children: [
              if (wide && authorized && channels.isNotEmpty) _sidebar(channels),
              Expanded(
                key: const ValueKey('channel-content'),
                child: CinePageFrame(
                  title: wide && authorized && channels.isNotEmpty
                      ? channelTitle(controller, channels[index])
                      : tr('频道'),
                  actions: wide && authorized && channels.isNotEmpty
                      ? [?blurAction]
                      : _actions(authorized),
                  search: authorized && channels.isNotEmpty
                      ? _messageSearch
                      : null,
                  searchHint: tr('搜索频道消息'),
                  body: (context, top, bottom, inset) => Padding(
                    padding: EdgeInsets.fromLTRB(inset, top, inset, 0),
                    child: !authorized
                        ? TelegramAuthView(controller: controller)
                        : channels.isEmpty
                        ? CineEmptyState(
                            icon: Icons.forum_outlined,
                            title: tr('暂无可见频道'),
                            description: tr('暂无可见订阅，请手动添加频道或在频道管理中显示已有订阅'),
                            primaryAction: CineEmptyAction(
                              label: tr('添加频道'),
                              onPressed: () =>
                                  showAddChannel(context, controller),
                            ),
                            secondaryAction: CineEmptyAction(
                              label: tr('频道管理'),
                              onPressed: _manage,
                            ),
                          )
                        : Column(
                            children: [
                              if (!wide) _ribbon(channels),
                              Expanded(
                                child: PageStorage(
                                  bucket: _bucket,
                                  child: PageView.builder(
                                    key: ValueKey(
                                      channels
                                          .map((channel) => channel.channelId)
                                          .join(','),
                                    ),
                                    controller: pageController!,
                                    itemCount: channels.length,
                                    physics: wide
                                        ? const NeverScrollableScrollPhysics()
                                        : null,
                                    onPageChanged: (value) =>
                                        _pageChanged(value, channels),
                                    itemBuilder: (context, position) =>
                                        ChannelTimelinePage(
                                          key: _timelines.putIfAbsent(
                                            channels[position].channelId,
                                            GlobalKey<ChannelTimelinePageState>
                                                .new,
                                          ),
                                          controller: controller,
                                          channelId:
                                              channels[position].channelId,
                                          embedded: true,
                                          bottomClearance: bottom,
                                          searchController: position == index
                                              ? _messageSearch
                                              : null,
                                          active: position == index,
                                        ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );
}
