import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_collection.dart';
import '../components/cine_cards.dart';
import '../components/glass_surface.dart';
import '../cover_blur.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import 'channel_manage_page.dart';
import 'channel_media_viewer.dart';
import 'channel_message_card.dart';
import 'channel_reels_page.dart';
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
  final _channelSearch = TextEditingController();
  final _messageKeys = <String, GlobalKey>{};
  final _viewportKey = GlobalKey();
  TelegramMediaFilter _filter = TelegramMediaFilter.all;
  ChannelViewMode _view = ChannelViewMode.feed;
  int? _selected;
  String? _group;
  String _hashtag = '', _signature = '', _highlight = '';
  bool _favorites = false, _peek = false, _collapsed = false, _loading = false;
  bool _pendingLoad = false, _pendingRefresh = false;
  bool _foreground = false, _initialViewSet = false;
  bool _loadScheduled = false;
  Timer? _readTimer;
  Timer? _debounce, _highlightTimer;
  late int _epoch = widget.controller.store.profileEpoch;
  TelegramController get controller => widget.controller;
  TelegramChannel? get _channel => controller.channels
      .where((channel) => channel.channelId == _selected)
      .firstOrNull;
  TelegramFeedKey get _key => (
    channelId: _selected!,
    query: _search.text.trim(),
    filter: _filter,
    hashtag: _hashtag,
  );

  @override
  void initState() {
    super.initState();
    _search.addListener(_searchChanged);
    _channelSearch.addListener(_changed);
    controller.addListener(_controllerChanged);
    _scroll.addListener(_scrolled);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controllerChanged();
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialViewSet) {
      _initialViewSet = true;
      _view = AppScope.formFactorOf(context) == FormFactor.television
          ? ChannelViewMode.gallery
          : ChannelViewMode.feed;
    }
    final foreground =
        ShellForeground.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!foreground) {
      _readTimer?.cancel();
      return;
    }
    _scheduleLoad();
  }

  void _scheduleLoad() {
    if (_loadScheduled || !_foreground) return;
    _loadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (mounted && _foreground) unawaited(_load());
    });
  }

  void _searchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) {
        setState(() {});
        unawaited(_load(refresh: true));
      }
    });
  }

  void _controllerChanged() {
    if (!mounted) return;
    if (_epoch != controller.store.profileEpoch) {
      _epoch = controller.store.profileEpoch;
      _selected = null;
      _group = null;
      _peek = false;
      _favorites = false;
      _signature = '';
      _hashtag = '';
      _messageKeys.clear();
      _search.clear();
    }
    if (_selected != null &&
        (_channel == null ||
            !_peek &&
                !controller.channelsFor().any(
                  (channel) => channel.channelId == _selected,
                ))) {
      _selected = null;
      _peek = false;
    }
    final signature =
        controller.status.state.name +
        controller
            .channelsFor(groupId: _group)
            .map(
              (channel) =>
                  '${channel.channelId}:${controller.store.telegram.preference(channel.channelId).includeInAll}',
            )
            .join(',');
    if (signature != _signature) {
      _signature = signature;
      _scheduleLoad();
    }
  }

  @override
  void dispose() {
    controller.removeListener(_controllerChanged);
    _debounce?.cancel();
    _highlightTimer?.cancel();
    _readTimer?.cancel();
    _scroll.dispose();
    _search.dispose();
    _channelSearch.dispose();
    super.dispose();
  }

  List<ChannelMessage> get _messages {
    if (_favorites) {
      final query = _search.text.trim().toLowerCase();
      return controller.bookmarks
          .map(
            (bookmark) =>
                controller.hydratedBookmark(bookmark) ?? bookmark.message,
          )
          .where(
            (message) =>
                (_selected == null || message.channelId == _selected) &&
                message.text.toLowerCase().contains(query) &&
                (_hashtag.isEmpty || message.text.contains(_hashtag)) &&
                (_filter == TelegramMediaFilter.all || _matchesFilter(message)),
          )
          .toList();
    }
    return _selected == null
        ? controller.aggregate(
            query: _search.text.trim(),
            filter: _filter,
            hashtag: _hashtag,
            groupId: _group,
          )
        : controller.feed(_key).items;
  }

  bool _matchesFilter(ChannelMessage message) => switch (_filter) {
    TelegramMediaFilter.all => true,
    TelegramMediaFilter.link =>
      message.linkPreview != null ||
          message.entities.any(
            (entity) => entity.type == 'url' || entity.type == 'text_url',
          ),
    TelegramMediaFilter.video => message.media.any(
      (media) => media.kind == 'video' || media.kind == 'gif',
    ),
    TelegramMediaFilter.photo => message.media.any(
      (media) => media.kind == 'photo',
    ),
    TelegramMediaFilter.audio => message.media.any(
      (media) => media.kind == 'audio' || media.kind == 'voice',
    ),
    TelegramMediaFilter.file => message.media.any(
      (media) => media.kind == 'document',
    ),
  };
  Future<void> _load({bool refresh = false, bool fromViewer = false}) async {
    if (!mounted || !_foreground && !fromViewer) return;
    if (_loading) {
      _pendingLoad = true;
      _pendingRefresh = _pendingRefresh || refresh;
      return;
    }
    if (controller.status.state != TelegramAuthState.authorized ||
        !controller.available) {
      return;
    }
    if (_favorites) {
      await controller.hydrateBookmarks();
      return;
    }
    final epoch = _epoch;
    final selected = _selected;
    setState(() => _loading = true);
    await channelAction(context, () async {
      if (selected == null) {
        await controller.loadAggregate(
          refresh: refresh,
          query: _search.text.trim(),
          filter: _filter,
          hashtag: _hashtag,
          groupId: _group,
        );
      } else if (_channel != null) {
        await controller.loadMessages(_key, refresh: refresh);
      }
    });
    if (!mounted) return;
    setState(() => _loading = false);
    if (epoch == _epoch) _scheduleRead();
    if (_pendingLoad) {
      final refresh = _pendingRefresh;
      _pendingLoad = false;
      _pendingRefresh = false;
      unawaited(_load(refresh: refresh));
    }
  }

  void _scrolled() {
    _scheduleRead();
    if (_scroll.hasClients && _scroll.position.extentAfter < 700) {
      unawaited(_load());
    }
  }

  void _scheduleRead() {
    _readTimer?.cancel();
    if (_selected == null ||
        !_foreground ||
        _favorites ||
        controller.store.isIncognito('telegram')) {
      return;
    }
    final id = _selected;
    _readTimer = Timer(const Duration(seconds: 1), () {
      final channel = _channel;
      if (!mounted ||
          channel == null ||
          id != _selected ||
          !_foreground ||
          !controller.available) {
        return;
      }
      final messages = _messages;
      final visible = messages.where((message) {
        final box = _messageKeys['${message.channelId}:${message.id}']
            ?.currentContext
            ?.findRenderObject();
        if (box is! RenderBox || !box.attached) return false;
        final top = box.localToGlobal(Offset.zero).dy;
        return top >= 0 && top < MediaQuery.sizeOf(context).height - 100;
      }).toList();
      if (visible.isEmpty) return;
      final latest = visible.map((message) => message.id).reduce(math.max);
      if (latest >
          controller.store.telegram
              .preference(channel.channelId)
              .lastReadMessageId) {
        unawaited(
          channelAction(
            context,
            () => controller.markRead(channel, latest, remote: false),
          ),
        );
      }
    });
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

  Future<void> _refresh() async {
    await controller.syncStatus();
    if (controller.status.state == TelegramAuthState.authorized) {
      await controller.refreshChannels();
      if (mounted) await _load(refresh: true);
    }
  }

  void _select(TelegramChannel? channel, {bool peek = false}) {
    setState(() {
      _selected = channel?.channelId;
      _peek = peek;
      _hashtag = '';
      _favorites = false;
      _view = channel == null
          ? _view
          : controller.store.telegram.preference(channel.channelId).defaultView;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_load());
  }

  Future<void> _manage() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ChannelManagePage(
        controller: controller,
        onBrowse: (channel) => _select(
          channel,
          peek:
              controller.store.telegram
                  .preference(channel.channelId)
                  .visibility !=
              ChannelVisibility.visible,
        ),
      ),
    ),
  );
  void _preview(String value) =>
      showAddChannel(context, controller, initial: value);
  Future<void> _searchDrama(String text) async {
    final query = await channelInput(
      context,
      tr('在发现页搜索'),
      initial: text.split('\n').first.characters.take(48).toString(),
    );
    if (query == null || query.trim().isEmpty || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SearchPage(
          store: controller.store,
          source: SourceSite.byId(controller.store.source),
          query: query.trim(),
          initialAggregate: true,
        ),
      ),
    );
  }

  Future<void> _locate(int channelId, int id) async {
    if (_view != ChannelViewMode.feed) {
      setState(() => _view = ChannelViewMode.feed);
    }
    final name = '$channelId:$id';
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!mounted) return;
      final target = _messageKeys[name]?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          duration: Motion.of(target, Motion.short),
          alignment: .2,
        );
        if (mounted) {
          setState(() => _highlight = name);
          _highlightTimer?.cancel();
          _highlightTimer = Timer(const Duration(seconds: 3), () {
            if (mounted) setState(() => _highlight = '');
          });
        }
        return;
      }
      final messages = _messages;
      final index = messages.indexWhere(
        (message) =>
            message.channelId == channelId &&
            (message.id == id || message.messageIds.contains(id)),
      );
      if (index >= 0 && _scroll.hasClients) {
        var offset = index * 350.0;
        final rendered = <({int index, RenderBox box})>[];
        for (final (position, message) in messages.indexed) {
          final box = _messageKeys['${message.channelId}:${message.id}']
              ?.currentContext
              ?.findRenderObject();
          if (box is RenderBox && box.attached && box.hasSize) {
            rendered.add((index: position, box: box));
          }
        }
        final viewport = _viewportKey.currentContext?.findRenderObject();
        if (rendered.isNotEmpty && viewport is RenderBox) {
          rendered.sort(
            (a, b) =>
                (a.index - index).abs().compareTo((b.index - index).abs()),
          );
          final nearest = rendered.first;
          final average =
              rendered.fold(0.0, (sum, item) => sum + item.box.size.height) /
              rendered.length;
          offset =
              _scroll.offset +
              nearest.box.localToGlobal(Offset.zero).dy -
              viewport.localToGlobal(Offset.zero).dy +
              (index - nearest.index) * average;
        }
        _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
        await WidgetsBinding.instance.endOfFrame;
        final matching = messages[index];
        final actualKey = '$channelId:${matching.id}';
        if (!mounted) return;
        final actualContext = _messageKeys[actualKey]?.currentContext;
        if (actualContext != null && actualContext.mounted) {
          await Scrollable.ensureVisible(
            actualContext,
            duration: Motion.of(actualContext, Motion.short),
          );
          if (mounted) {
            setState(() => _highlight = actualKey);
            _highlightTimer?.cancel();
            _highlightTimer = Timer(const Duration(seconds: 3), () {
              if (mounted) setState(() => _highlight = '');
            });
          }
          return;
        }
      } else {
        if (_selected == null || !controller.feed(_key).hasMore) break;
        await _load();
      }
    }
    if (mounted) channelNotice(context, tr('原消息尚未加载，可继续加载历史消息后定位'));
  }

  Future<void> _reels() async {
    if (_messages.isEmpty) await _load();
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => ChannelReelsPage(
          controller: controller,
          messages: _messages,
          loadMore: () async {
            await _load(fromViewer: true);
            return _messages;
          },
        ),
      ),
    );
  }

  Widget _channelStrip() {
    final channels = controller.channelsFor(groupId: _group);
    return SizedBox(
      height: 102,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: channels.length + 1,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return SizedBox(
                    width: 74,
                    child: FocusRing(
                      radius: 20,
                      child: InkWell(
                        onTap: () => _select(null),
                        borderRadius: BorderRadius.circular(20),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 6,
                          children: [
                            CircleAvatar(
                              backgroundColor: _selected == null
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer
                                  : null,
                              child: const Icon(Icons.dynamic_feed_outlined),
                            ),
                            Text(tr('全部'), style: AppDesign.of(context).meta),
                          ],
                        ),
                      ),
                    ),
                  );
                }
                final channel = channels[index - 1];
                final pref = controller.store.telegram.preference(
                  channel.channelId,
                );
                final unread =
                    pref.lastReadMessageId >= channel.topMessageId || pref.muted
                    ? 0
                    : channel.unreadCount;
                return SizedBox(
                  width: 78,
                  child: FocusRing(
                    radius: 20,
                    child: GestureDetector(
                      onSecondaryTap: () => showChannelQuickActions(
                        context,
                        controller,
                        channel,
                        () => _load(refresh: true),
                      ),
                      child: InkWell(
                        onTap: () => _select(channel),
                        onLongPress: () => showChannelQuickActions(
                          context,
                          controller,
                          channel,
                          () => _load(refresh: true),
                        ),
                        borderRadius: BorderRadius.circular(20),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: _selected == channel.channelId
                                ? Theme.of(context).colorScheme.primaryContainer
                                : null,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 6,
                              children: [
                                Badge(
                                  isLabelVisible: unread > 0,
                                  label: Text(
                                    unread > 99 ? '99+' : unread.toString(),
                                  ),
                                  child: ChannelAvatar(channel: channel),
                                ),
                                Row(
                                  children: [
                                    if (pref.pinned)
                                      const Icon(Icons.push_pin, size: 10),
                                    Expanded(
                                      child: Text(
                                        channelTitle(controller, channel),
                                        textAlign: TextAlign.center,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppDesign.of(context).meta,
                                      ),
                                    ),
                                    if (pref.muted)
                                      const Icon(Icons.volume_off, size: 12),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            tooltip: tr('频道管理'),
            onPressed: _manage,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
    );
  }

  Widget _sideChannel(TelegramChannel channel) {
    final pref = controller.store.telegram.preference(channel.channelId);
    final unread = pref.muted || pref.lastReadMessageId >= channel.topMessageId
        ? 0
        : channel.unreadCount;
    return _ChannelHoverTile(
      builder: (hovered) => GestureDetector(
        onSecondaryTap: () => showChannelQuickActions(
          context,
          controller,
          channel,
          () => _load(refresh: true),
        ),
        child: ListTile(
          selected: _selected == channel.channelId,
          leading: ChannelAvatar(channel: channel, size: 36),
          title: Text(
            channelTitle(controller, channel),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: pref.pinned ? Text(tr('置顶频道')) : null,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (unread > 0)
                Badge(label: Text(unread > 99 ? '99+' : unread.toString())),
              if (pref.muted) const Icon(Icons.volume_off, size: 14),
              if (hovered)
                IconButton(
                  tooltip: tr(
                    pref.visibility == ChannelVisibility.visible
                        ? '隐藏此频道'
                        : '恢复展示',
                  ),
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () => setChannelVisibility(
                    context,
                    controller,
                    channel,
                    pref.visibility == ChannelVisibility.visible
                        ? ChannelVisibility.hidden
                        : ChannelVisibility.visible,
                  ),
                  icon: Icon(
                    pref.visibility == ChannelVisibility.visible
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                ),
            ],
          ),
          onTap: () => _select(
            channel,
            peek:
                pref.visibility != ChannelVisibility.visible ||
                !controller.store.telegram.groupVisible(pref.groupId),
          ),
          onLongPress: () => showChannelQuickActions(
            context,
            controller,
            channel,
            () => _load(refresh: true),
          ),
        ),
      ),
    );
  }

  Widget _sidebar() {
    final groups = controller.store.telegram.groups.toList()
      ..sort((a, b) => a.order.compareTo(b.order));
    final query = _channelSearch.text.toLowerCase();
    bool matches(TelegramChannel channel) =>
        (channelTitle(controller, channel) + channel.username)
            .toLowerCase()
            .contains(query);
    return SizedBox(
      width: _collapsed ? 56 : 292,
      child: GlassSurface(
        padding: EdgeInsets.all(_collapsed ? 4 : 8),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: tr(_collapsed ? '展开频道栏' : '折叠频道栏'),
                onPressed: () => setState(() => _collapsed = !_collapsed),
                icon: Icon(
                  _collapsed ? Icons.chevron_right : Icons.chevron_left,
                ),
              ),
            ),
            if (!_collapsed) ...[
              TextField(
                controller: _channelSearch,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: tr('搜索频道'),
                  isDense: true,
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.dynamic_feed_outlined),
                      title: Text(tr('全部已展示')),
                      selected: _selected == null && _group == null,
                      onTap: () {
                        setState(() => _group = null);
                        _select(null);
                      },
                    ),
                    for (final group in [null, ...groups])
                      ExpansionTile(
                        initiallyExpanded: true,
                        title: Text(group?.name ?? tr('未分组')),
                        leading: group == null
                            ? const Icon(Icons.folder_outlined)
                            : Switch(
                                value: group.visible,
                                onChanged: (value) => channelAction(
                                  context,
                                  () => controller.store.setChannelGroupVisible(
                                    group.id,
                                    value,
                                  ),
                                ),
                              ),
                        children: [
                          if (group != null)
                            ListTile(
                              dense: true,
                              title: Text(tr('查看此分组')),
                              onTap: () {
                                setState(() => _group = group.id);
                                _select(null);
                              },
                            ),
                          for (final channel
                              in controller.channels.where((channel) {
                                final pref = controller.store.telegram
                                    .preference(channel.channelId);
                                return pref.visibility ==
                                        ChannelVisibility.visible &&
                                    pref.groupId == (group?.id ?? '') &&
                                    matches(channel);
                              }).toList()..sort((a, b) {
                                final left = controller.store.telegram
                                    .preference(a.channelId);
                                final right = controller.store.telegram
                                    .preference(b.channelId);
                                final pinned = (right.pinned ? 1 : 0).compareTo(
                                  left.pinned ? 1 : 0,
                                );
                                return pinned != 0
                                    ? pinned
                                    : left.order.compareTo(right.order);
                              }))
                            _sideChannel(channel),
                        ],
                      ),
                    ExpansionTile(
                      title: Text(
                        '${tr('已隐藏')} (${controller.channelsFor(visibility: ChannelVisibility.hidden).length})',
                      ),
                      leading: const Icon(Icons.visibility_off_outlined),
                      children: [
                        for (final channel
                            in controller
                                .channelsFor(
                                  visibility: ChannelVisibility.hidden,
                                )
                                .where(matches))
                          _sideChannel(channel),
                      ],
                    ),
                    ExpansionTile(
                      title: Text(tr('私密区')),
                      leading: Icon(
                        controller.store.channelVaultUnlocked
                            ? Icons.lock_open_outlined
                            : Icons.lock_outline,
                      ),
                      children: [
                        if (!controller.store.channelVaultUnlocked)
                          TextButton(
                            onPressed: () =>
                                unlockChannelVault(context, controller.store),
                            child: Text(tr('解锁私密区')),
                          )
                        else ...[
                          for (final channel
                              in controller
                                  .channelsFor(
                                    visibility: ChannelVisibility.vault,
                                  )
                                  .where(matches))
                            _sideChannel(channel),
                          TextButton(
                            onPressed: controller.store.lockChannelVault,
                            child: Text(tr('锁定私密区')),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _manage,
                icon: const Icon(Icons.tune),
                label: Text(tr('频道管理')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _filters() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      spacing: 6,
      children: [
        for (final (filter, title) in [
          (TelegramMediaFilter.all, '全部'),
          (TelegramMediaFilter.video, '视频'),
          (TelegramMediaFilter.photo, '图片'),
          (TelegramMediaFilter.file, '文件'),
          (TelegramMediaFilter.audio, '音频'),
        ])
          CineFilterPill(
            label: tr(title),
            selected: _filter == filter && !_favorites,
            onPressed: () {
              setState(() {
                _filter = filter;
                _favorites = false;
              });
              unawaited(_load(refresh: true));
            },
          ),
        CineFilterPill(
          label: tr('收藏'),
          icon: Icons.star_outline,
          selected: _favorites,
          onPressed: () {
            setState(() => _favorites = !_favorites);
            if (_favorites) {
              unawaited(controller.hydrateBookmarks());
            } else {
              unawaited(_load());
            }
          },
        ),
        const SizedBox(width: 4),
        CineRoundAction(
          icon: _view == ChannelViewMode.feed
              ? Icons.grid_view_rounded
              : Icons.view_agenda_outlined,
          label: tr('切换视图'),
          onPressed: () => setState(
            () => _view = _view == ChannelViewMode.feed
                ? ChannelViewMode.gallery
                : ChannelViewMode.feed,
          ),
        ),
        CineRoundAction(
          icon: Icons.swipe_up_alt_rounded,
          label: tr('刷视频'),
          onPressed: _reels,
        ),
        if (_hashtag.isNotEmpty)
          InputChip(
            label: Text(_hashtag),
            onDeleted: () {
              setState(() => _hashtag = '');
              unawaited(_load(refresh: true));
            },
          ),
      ],
    ),
  );
  Widget _timeline(double bottom, bool television) {
    final messages = _messages;
    final messageIds = {
      for (final message in messages) '${message.channelId}:${message.id}',
    };
    _messageKeys.removeWhere((key, _) => !messageIds.contains(key));
    final feed = _selected == null ? null : controller.feed(_key);
    final gallery = _view == ChannelViewMode.gallery;
    final mediaItems = [
      for (final message in messages)
        for (final (index, media) in message.media.indexed)
          if ({'photo', 'video', 'gif', 'sticker'}.contains(media.kind))
            (message: message, media: media, index: index),
    ];
    final feedError = _favorites
        ? ''
        : feed?.error ??
              controller.aggregateError(
                query: _search.text.trim(),
                filter: _filter,
                hashtag: _hashtag,
                groupId: _group,
              );
    final error = feedError.isEmpty ? controller.error : feedError;
    if (messages.isEmpty && !_loading) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: 24, bottom: bottom),
        children: [
          CineNotice(message: error.isNotEmpty ? error : tr('暂无消息，试试刷新或调整筛选')),
          Center(
            child: TextButton(
              onPressed: () => _load(refresh: true),
              child: Text(tr('刷新')),
            ),
          ),
        ],
      );
    }
    final footer = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (error.isNotEmpty) CineNotice(message: error, warning: true),
          if (_loading || feed?.loading == true)
            const CircularProgressIndicator()
          else
            TextButton(
              onPressed: !_favorites && feed?.hasMore == false
                  ? null
                  : () => _load(),
              child: Text(
                tr(
                  _favorites
                      ? '刷新'
                      : feed?.hasMore == false
                      ? '已加载全部消息'
                      : '加载更多',
                ),
              ),
            ),
        ],
      ),
    );
    if (gallery) {
      return LayoutBuilder(
        builder: (context, constraints) => CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (mediaItems.isEmpty && !_loading)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: CineNotice(message: tr('当前消息暂无图片或视频，试试切换消息流或调整筛选')),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.all(4),
              sliver: SliverGrid.builder(
                itemCount: mediaItems.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount:
                      (constraints.maxWidth / (television ? 280 : 190))
                          .floor()
                          .clamp(2, 6),
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemBuilder: (context, index) {
                  final item = mediaItems[index];
                  return ChannelMediaTile(
                    key: ValueKey(
                      '${item.message.channelId}:${item.message.id}:${item.index}:${item.media.mediaKey}',
                    ),
                    controller: controller,
                    message: item.message,
                    media: item.media,
                    badge: item.message.media.length > 1
                        ? '${item.index + 1}/${item.message.media.length}'
                        : null,
                    onOpen: (_) => showChannelMediaViewer(
                      context,
                      controller,
                      item.message,
                      index: item.index,
                      onLocate: () =>
                          _locate(item.message.channelId, item.message.id),
                    ),
                  );
                },
              ),
            ),
            SliverToBoxAdapter(child: footer),
            SliverToBoxAdapter(child: SizedBox(height: bottom)),
          ],
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: bottom),
      itemCount: messages.length + 1,
      itemBuilder: (context, index) {
        if (index == messages.length) return footer;
        final message = messages[index];
        final key = '${message.channelId}:${message.id}';
        final channel = controller.channels
            .where((channel) => channel.channelId == message.channelId)
            .firstOrNull;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              key: _messageKeys.putIfAbsent(key, GlobalKey.new),
              padding: const EdgeInsets.only(bottom: 12),
              child: ChannelMessageCard(
                controller: controller,
                message: message,
                channelName: channel == null
                    ? tr('已收藏消息')
                    : channelTitle(controller, channel),
                highlighted: _highlight == key,
                onHashtag: (value) {
                  setState(() => _hashtag = value);
                  unawaited(_load(refresh: true));
                },
                onChannel: _preview,
                onReply: (id) => _locate(message.channelId, id),
                onSearch: _searchDrama,
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final authorized =
          controller.status.state == TelegramAuthState.authorized;
      final television =
          AppScope.formFactorOf(context) == FormFactor.television;
      final blur = CoverBlurScope.of(context);
      final channel = _channel;
      return CinePageFrame(
        title: tr('频道'),
        count: authorized ? controller.channelsFor().length : null,
        search: authorized ? _search : null,
        searchHint: tr('搜索频道消息'),
        busy: _loading || controller.loadingChannels,
        maxContentWidth: null,
        actions: [
          if (blur != null && blur.enabled)
            CineRoundAction(
              icon: blur.mode == CoverBlur.off
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              label: tr('模糊媒体封面'),
              selected: blur.mode != CoverBlur.off,
              onPressed: blur.onToggle,
            ),
          if (authorized)
            CineRoundAction(
              icon: Icons.tune_rounded,
              label: tr('频道管理'),
              onPressed: _manage,
            ),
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
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 820 && !television;
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (wide) ...[_sidebar(), const SizedBox(width: 16)],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (!wide) _channelStrip(),
                              if (channel != null)
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        channelTitle(controller, channel),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppDesign.of(
                                          context,
                                        ).sectionTitle,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: tr('频道设置'),
                                      onPressed: () => showChannelSettings(
                                        context,
                                        controller,
                                        channel,
                                      ),
                                      icon: const Icon(Icons.more_horiz),
                                    ),
                                  ],
                                ),
                              if (channel != null &&
                                  _peek &&
                                  controller.store.telegram
                                          .preference(channel.channelId)
                                          .visibility !=
                                      ChannelVisibility.visible)
                                Row(
                                  children: [
                                    Expanded(
                                      child: CineNotice(
                                        message: tr('正在临时浏览隐藏频道'),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () => setChannelVisibility(
                                        context,
                                        controller,
                                        channel,
                                        ChannelVisibility.visible,
                                      ),
                                      child: Text(tr('恢复展示')),
                                    ),
                                  ],
                                ),
                              _filters(),
                              if (channel != null &&
                                  controller.store.telegram
                                          .preference(channel.channelId)
                                          .lastReadMessageId >
                                      0)
                                Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  children: [
                                    TextButton.icon(
                                      onPressed: () => _locate(
                                        channel.channelId,
                                        controller.store.telegram
                                            .preference(channel.channelId)
                                            .lastReadMessageId,
                                      ),
                                      icon: const Icon(
                                        Icons.bookmark_border,
                                        size: 16,
                                      ),
                                      label: Text(tr('上次读到这里')),
                                    ),
                                    TextButton.icon(
                                      onPressed: () => channelAction(
                                        context,
                                        () => controller.markRead(
                                          channel,
                                          channel.topMessageId,
                                          remote: !controller.store.isIncognito(
                                            'telegram',
                                          ),
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.done_all,
                                        size: 16,
                                      ),
                                      label: Text(tr('全部标为已读')),
                                    ),
                                  ],
                                )
                              else if (channel != null)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton(
                                    onPressed: () => channelAction(
                                      context,
                                      () => controller.markRead(
                                        channel,
                                        channel.topMessageId,
                                        remote: !controller.store.isIncognito(
                                          'telegram',
                                        ),
                                      ),
                                    ),
                                    child: Text(tr('全部标为已读')),
                                  ),
                                ),
                              Expanded(
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      child: RefreshIndicator(
                                        key: _viewportKey,
                                        onRefresh: () => _load(refresh: true),
                                        child: _timeline(bottom, television),
                                      ),
                                    ),
                                    Positioned(
                                      right: 8,
                                      bottom: math.max(12, bottom),
                                      child: FloatingActionButton.small(
                                        heroTag: 'telegram-latest',
                                        tooltip: tr('回到最新消息'),
                                        onPressed: reselect,
                                        child: const Icon(
                                          Icons.vertical_align_top_rounded,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
      );
    },
  );
}

class _ChannelHoverTile extends StatefulWidget {
  const _ChannelHoverTile({required this.builder});
  final Widget Function(bool active) builder;
  @override
  State<_ChannelHoverTile> createState() => _ChannelHoverTileState();
}

class _ChannelHoverTileState extends State<_ChannelHoverTile> {
  bool _hovered = false, _focused = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: Focus(
      canRequestFocus: false,
      onFocusChange: (value) => setState(() => _focused = value),
      child: widget.builder(_hovered || _focused),
    ),
  );
}
