import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import '../theme/motion.dart';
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
  final _scroll = ScrollController();
  final _search = TextEditingController();
  bool _foreground = false, _scheduled = false, _unread = false;
  String? _group;
  late int _epoch = controller.store.profileEpoch;
  TelegramController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _search.addListener(_changed);
    _scroll.addListener(_scrolled);
    controller.addListener(_controllerChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final foreground =
        ShellForeground.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground) {
      _scheduleLoad();
    } else {
      controller.pauseDirectory();
    }
  }

  void _changed() => setState(() {});

  void _controllerChanged() {
    if (_epoch != controller.store.profileEpoch) {
      _epoch = controller.store.profileEpoch;
      _group = null;
      _unread = false;
      _search.clear();
    }
    _scheduleLoad();
  }

  void _scheduleLoad() {
    if (_scheduled ||
        !_foreground ||
        controller.directoryLoaded ||
        controller.loadingChannels ||
        controller.directoryError.isNotEmpty ||
        controller.status.state != TelegramAuthState.authorized) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _foreground && !controller.directoryLoaded) {
        unawaited(controller.loadMoreChannels());
      }
    });
  }

  void _scrolled() {
    if (_foreground &&
        _search.text.isEmpty &&
        _group == null &&
        !_unread &&
        _scroll.position.extentAfter < 500 &&
        controller.directoryError.isEmpty) {
      unawaited(controller.loadMoreChannels());
    }
  }

  Future<void> _refresh() async {
    await controller.syncStatus();
    if (mounted &&
        _foreground &&
        controller.status.state == TelegramAuthState.authorized) {
      await controller.refreshChannels();
    }
  }

  void reselect() {
    if (_scroll.hasClients && _scroll.offset > 0) {
      unawaited(
        _scroll.animateTo(
          0,
          duration: Motion.of(context, Motion.short),
          curve: Curves.easeOut,
        ),
      );
    } else {
      unawaited(_refresh());
    }
  }

  Future<void> _browse(TelegramChannel channel) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ChannelTimelinePage(
            controller: controller,
            channelId: channel.channelId,
          ),
        ),
      );

  Future<void> _manage() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ChannelManagePage(
        controller: controller,
        onBrowse: (channel) => unawaited(_browse(channel)),
      ),
    ),
  );

  @override
  void dispose() {
    controller.removeListener(_controllerChanged);
    controller.pauseDirectory();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  bool _hasUnread(TelegramChannel channel) =>
      channel.unreadCount > 0 &&
      controller.store.telegram
              .preference(channel.channelId)
              .lastReadMessageId <
          channel.topMessageId;

  Widget _filters() {
    final groups =
        controller.store.telegram.groups
            .where((group) => group.visible)
            .toList()
          ..sort((a, b) => a.order.compareTo(b.order));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: CineSpace.spaceXS),
      child: Row(
        spacing: CineSpace.spaceXS,
        children: [
          CineFilterPill(
            label: tr('全部订阅'),
            selected: _group == null && !_unread,
            onPressed: () => setState(() {
              _group = null;
              _unread = false;
            }),
          ),
          CineFilterPill(
            label: tr('未读'),
            icon: Icons.mark_chat_unread_outlined,
            selected: _unread,
            onPressed: () => setState(() => _unread = !_unread),
          ),
          for (final group in groups)
            CineFilterPill(
              label: group.name,
              selected: _group == group.id,
              onPressed: () =>
                  setState(() => _group = _group == group.id ? null : group.id),
            ),
        ],
      ),
    );
  }

  Widget _subscription(TelegramChannel channel) {
    final design = AppDesign.of(context);
    final preference = controller.store.telegram.preference(channel.channelId);
    final unread = _hasUnread(channel) && !preference.muted;
    final preview = channel.lastMessagePreview;
    return RepaintBoundary(
      child: CineGroupedCard(
        padding: EdgeInsets.zero,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: CineSpace.spaceSM,
            vertical: CineSpace.spaceXS,
          ),
          leading: ChannelAvatar(channel: channel),
          title: Row(
            children: [
              if (preference.pinned)
                Padding(
                  padding: const EdgeInsets.only(right: CineSpace.spaceXXS),
                  child: Icon(
                    Icons.push_pin_rounded,
                    size: 14,
                    color: design.textSecondary,
                  ),
                ),
              Expanded(
                child: Text(
                  channelTitle(controller, channel),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: design.cardTitle,
                ),
              ),
              if (channel.verified)
                Padding(
                  padding: const EdgeInsets.only(left: CineSpace.spaceXXS),
                  child: Icon(
                    Icons.verified_rounded,
                    size: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              if (preference.muted)
                Padding(
                  padding: const EdgeInsets.only(left: CineSpace.spaceXXS),
                  child: Icon(
                    Icons.notifications_off_outlined,
                    size: 16,
                    color: design.textSecondary,
                  ),
                ),
            ],
          ),
          subtitle: Text(
            preview.isNotEmpty
                ? preview
                : channel.username.isNotEmpty
                ? '@${channel.username}'
                : tr('点击浏览频道内容'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: design.meta,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (unread)
                CineBadge(
                  label: channel.unreadCount > 99
                      ? '99+'
                      : '${channel.unreadCount}',
                  tone: CineBadgeTone.accent,
                  semanticLabel: tr('未读消息'),
                ),
              IconButton(
                tooltip: tr('频道设置'),
                onPressed: () =>
                    showChannelSettings(context, controller, channel),
                icon: const Icon(Icons.more_horiz),
              ),
            ],
          ),
          onTap: () => _browse(channel),
          onLongPress: () => showChannelSettings(context, controller, channel),
        ),
      ),
    );
  }

  Widget _directory(double bottom) {
    final query = _search.text.trim().toLowerCase();
    final channels = controller
        .channelsFor(groupId: _group)
        .where(
          (channel) =>
              (!_unread || _hasUnread(channel)) &&
              (channelTitle(
                    controller,
                    channel,
                  ).toLowerCase().contains(query) ||
                  channel.username.toLowerCase().contains(query)),
        )
        .toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CineSpace.spaceSM),
              child: CineSectionHeader(
                title: tr('我的订阅'),
                count: channels.length,
                actionLabel: tr('添加频道'),
                actionIcon: Icons.add_rounded,
                onAction: () => showAddChannel(context, controller),
              ),
            ),
          ),
          if (channels.isEmpty && !controller.loadingChannels)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: CineSpace.spaceLG,
                ),
                child: CineNotice(
                  message: tr(
                    query.isNotEmpty || _unread || _group != null
                        ? '当前已加载的订阅中没有匹配频道'
                        : '暂无订阅，添加频道或继续加载账号频道',
                  ),
                ),
              ),
            ),
          SliverList.builder(
            itemCount: channels.length,
            itemBuilder: (context, index) => Padding(
              key: ValueKey(channels[index].channelId),
              padding: const EdgeInsets.only(bottom: CineSpace.spaceXS),
              child: _subscription(channels[index]),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CineSpace.spaceMD),
              child: Column(
                children: [
                  if (controller.directoryError.isNotEmpty)
                    CineNotice(
                      message: controller.directoryError,
                      warning: true,
                    ),
                  if (controller.loadingChannels)
                    const Padding(
                      padding: EdgeInsets.all(CineSpace.spaceSM),
                      child: CircularProgressIndicator(),
                    )
                  else if (controller.directoryError.isNotEmpty ||
                      !controller.directoryLoaded ||
                      controller.hasMoreChannels)
                    TextButton.icon(
                      onPressed:
                          controller.directoryLoaded &&
                              !controller.hasMoreChannels
                          ? controller.refreshChannels
                          : controller.loadMoreChannels,
                      icon: Icon(
                        controller.directoryError.isEmpty
                            ? Icons.expand_more_rounded
                            : Icons.refresh_rounded,
                      ),
                      label: Text(
                        tr(
                          controller.directoryError.isEmpty ? '继续加载账号频道' : '重试',
                        ),
                      ),
                    )
                  else
                    Text(tr('已加载全部订阅'), style: AppDesign.of(context).meta),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: bottom)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final authorized =
          controller.available &&
          controller.status.state == TelegramAuthState.authorized;
      return CinePageFrame(
        title: tr('频道'),
        count: authorized ? controller.channelsFor().length : null,
        search: authorized ? _search : null,
        searchHint: tr('搜索已加载的订阅'),
        busy: controller.loadingChannels,
        maxContentWidth: 960,
        actions: [
          if (authorized) ...[
            CineRoundAction(
              icon: Icons.star_outline_rounded,
              label: tr('频道收藏'),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => ChannelTimelinePage(controller: controller),
                ),
              ),
            ),
            CineRoundAction(
              icon: Icons.tune_rounded,
              label: tr('频道管理'),
              onPressed: _manage,
            ),
          ],
          CineRoundAction(
            icon: Icons.account_circle_outlined,
            label: tr('Telegram 账号'),
            onPressed: () => showTelegramAccount(context, controller),
          ),
        ],
        body: (context, top, bottom, inset) => Padding(
          padding: EdgeInsets.fromLTRB(inset, top, inset, 0),
          child: !authorized
              ? TelegramAuthView(controller: controller)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _filters(),
                    Expanded(child: _directory(bottom)),
                  ],
                ),
        ),
      );
    },
  );
}
