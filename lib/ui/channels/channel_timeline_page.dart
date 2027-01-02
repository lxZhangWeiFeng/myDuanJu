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
import '../cover_blur.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/motion.dart';
import 'channel_manage_page.dart';
import 'channel_media_viewer.dart';
import 'channel_message_card.dart';
import 'channel_reels_page.dart';
import 'channel_widgets.dart';

class ChannelTimelinePage extends StatefulWidget {
  const ChannelTimelinePage({
    super.key,
    required this.controller,
    this.channelId,
  });
  final TelegramController controller;
  final int? channelId;

  @override
  State<ChannelTimelinePage> createState() => _ChannelTimelinePageState();
}

class _ChannelTimelinePageState extends State<ChannelTimelinePage>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _messageKeys = <String, GlobalKey>{};
  final _viewportKey = GlobalKey();
  TelegramMediaFilter _filter = TelegramMediaFilter.all;
  ChannelViewMode _view = ChannelViewMode.feed;
  String _hashtag = '', _highlight = '';
  bool _favorites = false, _loading = false, _foreground = false;
  bool _routeVisible = false, _resumed = true;
  bool _refreshing = false, _resumeLoad = false, _resumeRefresh = false;
  int _bookmarkLimit = 20;
  Timer? _readTimer, _debounce, _highlightTimer;
  Object? _loadToken;
  ({bool favorites, TelegramFeedKey? key, int limit})? _loadQuery;
  Future<void>? _loadTask;
  late final int _epoch = controller.store.profileEpoch;
  TelegramController get controller => widget.controller;
  int? get _selected => widget.channelId;
  TelegramChannel? get _channel =>
      _selected == null ? null : controller.channel(_selected!);
  TelegramFeedKey get _key => (
    channelId: _selected!,
    query: _search.text.trim(),
    filter: _filter,
    hashtag: _hashtag,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _favorites = _selected == null;
    if (_selected case final id?) {
      _view = controller.store.telegram.preference(id).defaultView;
    }
    _search.addListener(_searchChanged);
    _scroll.addListener(_scrolled);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible =
        ShellForeground.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    _syncForeground();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed && !_foreground && _loadTask != null) {
      _cancelLoad(remember: true);
    }
    _syncForeground();
  }

  void _syncForeground() {
    final foreground = _routeVisible && _resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!foreground) {
      _readTimer?.cancel();
      _cancelLoad(remember: true);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _foreground &&
          (_favorites || _resumeLoad || !controller.feed(_key).loaded)) {
        unawaited(_load(refresh: _resumeLoad && _resumeRefresh));
      }
    });
  }

  void _searchChanged() {
    _debounce?.cancel();
    _cancelLoad();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _bookmarkLimit = 20);
      unawaited(_load(refresh: true));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _highlightTimer?.cancel();
    _readTimer?.cancel();
    if (_selected case final id?) controller.retainHistory(id);
    controller.cancelBookmarks();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _cancelLoad({bool remember = false}) {
    _resumeLoad = remember && _loadTask != null;
    _resumeRefresh = _resumeLoad && _refreshing;
    _loadToken = null;
    _loadQuery = null;
    _loadTask = null;
    _loading = false;
    controller.cancelHistory();
    controller.cancelBookmarks();
  }

  List<ChannelBookmark> get _bookmarks {
    final query = _search.text.trim().toLowerCase();
    return controller.bookmarks.where((bookmark) {
      final message = bookmark.message;
      return (_selected == null || message.channelId == _selected) &&
          message.text.toLowerCase().contains(query) &&
          (_hashtag.isEmpty || message.text.contains(_hashtag)) &&
          (_filter == TelegramMediaFilter.all || _matchesFilter(message));
    }).toList();
  }

  List<ChannelMessage> get _messages => _favorites
      ? _bookmarks
            .take(_bookmarkLimit)
            .map(
              (bookmark) =>
                  controller.hydratedBookmark(bookmark) ?? bookmark.message,
            )
            .toList()
      : controller.feed(_key).items;

  Future<void> _load({bool refresh = false, bool fromViewer = false}) async {
    if (!mounted ||
        !_resumed ||
        !_foreground && !fromViewer ||
        _epoch != controller.store.profileEpoch ||
        !controller.available ||
        controller.status.state != TelegramAuthState.authorized) {
      return;
    }
    final query = (
      favorites: _favorites,
      key: _selected == null ? null : _key,
      limit: _favorites ? _bookmarkLimit : 0,
    );
    if (_loadTask != null && _loadQuery == query && !refresh) {
      return _loadTask;
    }
    if (!query.favorites && !refresh && !controller.feed(query.key!).hasMore) {
      if (_loadTask != null) _cancelLoad();
      return;
    }
    final bookmarks = query.favorites
        ? _bookmarks.take(query.limit).toList()
        : const <ChannelBookmark>[];
    _cancelLoad();
    final token = Object();
    _loadToken = token;
    _loadQuery = query;
    _refreshing = refresh;
    setState(() => _loading = true);
    _loadTask =
        channelAction(context, () async {
          if (query.favorites) {
            await controller.hydrateBookmarks(items: bookmarks);
          } else if (_channel != null) {
            await controller.loadMessages(query.key!, refresh: refresh);
          }
        }).whenComplete(() {
          if (!mounted || _loadToken != token) return;
          _loadTask = null;
          _loadQuery = null;
          setState(() => _loading = false);
          _scheduleRead();
        });
    return _loadTask;
  }

  void _scrolled() {
    _scheduleRead();
    if (!_favorites &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 700) {
      unawaited(_load());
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
      unawaited(_load(refresh: true));
    }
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
    if (_favorites || _messages.isEmpty) await _load();
    if (!mounted || !_foreground) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => ChannelReelsPage(
          controller: controller,
          messages: _messages,
          loadMore: () async {
            if (!mounted || !_resumed) return _messages;
            if (_favorites) {
              final count = _bookmarks.length;
              if (_bookmarkLimit >= count) return _messages;
              setState(
                () => _bookmarkLimit = math.min(_bookmarkLimit + 20, count),
              );
            }
            await _load(fromViewer: true);
            return _messages;
          },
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
          (TelegramMediaFilter.link, '链接'),
        ])
          CineFilterPill(
            label: tr(title),
            selected: _filter == filter && !_favorites,
            onPressed: () {
              setState(() {
                _filter = filter;
                _favorites = _selected == null;
                _bookmarkLimit = 20;
              });
              unawaited(_load(refresh: true));
            },
          ),
        if (_selected != null)
          CineFilterPill(
            label: tr('收藏'),
            icon: Icons.star_outline,
            selected: _favorites,
            onPressed: () {
              setState(() {
                _favorites = !_favorites;
                _bookmarkLimit = 20;
              });
              unawaited(_load());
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
      if (gallery)
        for (final message in messages)
          for (final (index, media) in message.media.indexed)
            if ({'photo', 'video', 'gif', 'sticker'}.contains(media.kind))
              (message: message, media: media, index: index),
    ];
    final error = _favorites ? controller.bookmarkError : feed!.error;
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
          if (_favorites &&
              _bookmarks
                  .take(_bookmarkLimit)
                  .any(
                    (bookmark) =>
                        controller.channel(bookmark.message.channelId) == null,
                  ))
            CineNotice(message: tr('部分收藏所属频道尚未加载，请返回订阅目录继续加载以查看媒体')),
          if (_loading || feed?.loading == true)
            const CircularProgressIndicator()
          else
            TextButton(
              onPressed: _favorites
                  ? (_bookmarkLimit < _bookmarks.length
                        ? () {
                            setState(() => _bookmarkLimit += 20);
                            unawaited(_load());
                          }
                        : null)
                  : feed!.hasMore
                  ? () => _load()
                  : null,
              child: Text(
                tr(
                  _favorites
                      ? (_bookmarkLimit < _bookmarks.length
                            ? '加载更多'
                            : '已加载全部收藏')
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
        final channel = controller.channel(message.channelId);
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
    listenable: Listenable.merge([controller, controller.historyChanges]),
    builder: (context, _) {
      final channel = _channel;
      final accessible =
          controller.available &&
          _epoch == controller.store.profileEpoch &&
          controller.status.state == TelegramAuthState.authorized &&
          (_selected == null || channel != null);
      final television =
          AppScope.formFactorOf(context) == FormFactor.television;
      final blur = CoverBlurScope.of(context);
      return CinePageFrame(
        title: channel == null ? tr('频道收藏') : channelTitle(controller, channel),
        back: true,
        search: accessible ? _search : null,
        searchHint: tr('搜索频道消息'),
        busy: _loading,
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
          if (channel != null)
            CineRoundAction(
              icon: Icons.more_horiz,
              label: tr('频道设置'),
              onPressed: () =>
                  showChannelSettings(context, controller, channel),
            ),
        ],
        body: (context, top, bottom, inset) => Padding(
          padding: EdgeInsets.fromLTRB(inset, top, inset, 0),
          child: !accessible
              ? Center(child: CineNotice(message: tr('频道不可访问，请返回目录刷新')))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _filters(),
                    if (channel != null && !_favorites)
                      Row(
                        children: [
                          if (controller.store.telegram
                                  .preference(channel.channelId)
                                  .lastReadMessageId >
                              0)
                            TextButton.icon(
                              onPressed: () => _locate(
                                channel.channelId,
                                controller.store.telegram
                                    .preference(channel.channelId)
                                    .lastReadMessageId,
                              ),
                              icon: const Icon(Icons.bookmark_border, size: 18),
                              label: Text(tr('上次阅读')),
                            ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => channelAction(
                              context,
                              () => controller.markRead(
                                channel,
                                channel.topMessageId,
                              ),
                            ),
                            child: Text(tr('全部标为已读')),
                          ),
                        ],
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
      );
    },
  );
}
