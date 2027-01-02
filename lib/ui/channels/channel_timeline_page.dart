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
import '../components/cine_poster_card.dart';
import '../theme/app_design.dart';
import '../cover_blur.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../shell/shell_metrics.dart';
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
    this.root = false,
    this.embedded = false,
    this.active = true,
    this.bottomClearance,
    this.searchController,
    this.tabs,
    this.actions = const [],
  });
  final TelegramController controller;
  final int? channelId;
  final bool root, embedded, active;
  final double? bottomClearance;
  final TextEditingController? searchController;
  final Widget? tabs;
  final List<Widget> actions;

  @override
  State<ChannelTimelinePage> createState() => ChannelTimelinePageState();
}

class ChannelTimelinePageState extends State<ChannelTimelinePage>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.embedded;

  final _scroll = ScrollController();
  final _showLatest = ValueNotifier(false);
  bool _readHintDismissed = false;
  final _localSearch = TextEditingController();
  TextEditingController? _listeningSearch;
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
  late Listenable _readHintListenable;
  late Listenable _feedListenable;
  late Listenable _cardListenable;
  TelegramController get controller => widget.controller;
  TextEditingController get _search => widget.searchController ?? _localSearch;
  bool get _singleScroll => _scroll.positions.length == 1;
  int? get _selected => widget.channelId;
  TelegramChannel? get _channel =>
      _selected == null ? null : controller.channel(_selected!);
  TelegramFeedKey get _key => (
    channelId: _selected!,
    query: _search.text.trim(),
    filter: _filter,
    hashtag: _hashtag,
  );

  void _bindListenables() {
    _readHintListenable = Listenable.merge([
      controller,
      controller.store.channelReadListenable,
    ]);
    _feedListenable = Listenable.merge([
      controller.historyChanges,
      controller.bookmarksChanges,
    ]);
    _cardListenable = Listenable.merge([
      controller.bookmarksChanges,
      controller.channelChanges,
      controller.translation.revision,
    ]);
  }

  @override
  void initState() {
    super.initState();
    _bindListenables();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _favorites = _selected == null;
    if (_selected case final id?) {
      _view = controller.store.telegram.preference(id).defaultView;
    }
    _bindSearchController(_search);
    _scroll.addListener(_scrolled);
  }

  void _bindSearchController(TextEditingController search) {
    if (identical(_listeningSearch, search)) return;
    _listeningSearch?.removeListener(_searchChanged);
    _listeningSearch = search;
    search.addListener(_searchChanged);
  }

  void prepareSearchHandoff() {
    _debounce?.cancel();
    _debounce = null;
    _cancelLoad();
    _listeningSearch?.removeListener(_searchChanged);
    _listeningSearch = null;
    _localSearch.clear();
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
    final foreground = _routeVisible && _resumed && widget.active;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (!foreground) {
      _readTimer?.cancel();
      _cancelLoad(remember: true);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _foreground && _selected != null) {
        unawaited(
          channelAction(
            context,
            () => controller.refreshChannelSnapshots(channelIds: [_selected!]),
          ),
        );
      }
      if (mounted &&
          _foreground &&
          (_favorites || _resumeLoad || !controller.feed(_key).loaded)) {
        unawaited(_load(refresh: _resumeLoad && _resumeRefresh));
      }
    });
  }

  @override
  void didUpdateWidget(ChannelTimelinePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _bindListenables();
    }
    if (oldWidget.searchController != widget.searchController) {
      _debounce?.cancel();
      _debounce = null;
      _cancelLoad();
      _bindSearchController(_search);
    }
    if (oldWidget.active != widget.active) _syncForeground();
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
    if (_foreground) controller.cancelBookmarks();
    _showLatest.dispose();
    _scroll.dispose();
    _listeningSearch?.removeListener(_searchChanged);
    _localSearch.dispose();
    super.dispose();
  }

  void _cancelLoad({bool remember = false}) {
    _resumeLoad = remember && _loadTask != null;
    _resumeRefresh = _resumeLoad && _refreshing;
    final hadTask = _loadTask != null;
    _loadToken = null;
    _loadQuery = null;
    _loadTask = null;
    _loading = false;
    if (hadTask) {
      controller.cancelHistory();
      controller.cancelBookmarks();
    }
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
    if (!_singleScroll) return;
    _showLatest.value = _scroll.offset > 480;
    _scheduleRead();
    if (!_favorites && _scroll.position.extentAfter < 700) {
      unawaited(_load());
    }
  }

  void reselect() {
    if (_singleScroll && _scroll.offset > 0) {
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
      if (index >= 0 && _singleScroll) {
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
            selected: _filter == filter,
            onPressed: () {
              setState(() {
                _filter = filter;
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
              final next = !_favorites;
              setState(() {
                _favorites = next;
                _bookmarkLimit = 20;
              });
              if (next || !controller.feed(_key).loaded) {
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
      if (gallery)
        for (final message in messages)
          for (final (index, media) in message.media.indexed)
            if ({'photo', 'video', 'gif', 'sticker'}.contains(media.kind))
              (message: message, media: media, index: index),
    ];
    final error = _favorites ? controller.bookmarkError : feed!.error;
    if (messages.isEmpty && _loading) return _skeleton(gallery);
    if (messages.isEmpty || gallery && mediaItems.isEmpty && !_loading) {
      final guide =
          gallery &&
          mediaItems.isEmpty &&
          _filter == TelegramMediaFilter.all &&
          error.isEmpty;
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(bottom: bottom),
        children: [
          CineEmptyState(
            icon: error.isNotEmpty
                ? Icons.cloud_off_rounded
                : gallery
                ? Icons.photo_library_outlined
                : Icons.forum_outlined,
            title: tr(
              error.isNotEmpty
                  ? '加载失败'
                  : gallery
                  ? '暂无图片或视频'
                  : '暂无消息',
            ),
            description: error.isNotEmpty
                ? error
                : tr(gallery ? '当前消息暂无图片或视频，试试切换消息流或调整筛选' : '暂无消息，试试刷新或调整筛选'),
            primaryAction: CineEmptyAction(
              label: tr(
                guide
                    ? '图片'
                    : error.isNotEmpty
                    ? '重试'
                    : '刷新',
              ),
              onPressed: () {
                if (guide) setState(() => _filter = TelegramMediaFilter.photo);
                unawaited(_load(refresh: true));
              },
            ),
            secondaryAction: guide
                ? CineEmptyAction(
                    label: tr('视频'),
                    onPressed: () {
                      setState(() => _filter = TelegramMediaFilter.video);
                      unawaited(_load(refresh: true));
                    },
                  )
                : null,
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
              child: ListenableBuilder(
                listenable: _cardListenable,
                builder: (context, _) => ChannelMessageCard(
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
          ),
        );
      },
    );
  }

  Widget _skeleton(bool gallery) => CineShimmerScope(
    animate: _foreground,
    child: ListView(
      controller: _scroll,
      children: [
        for (var row = 0; row < 3; row++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: gallery
                ? Row(
                    spacing: 8,
                    children: [
                      for (var cell = 0; cell < 3; cell++)
                        Expanded(
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: _placeholder(),
                          ),
                        ),
                    ],
                  )
                : CineGroupedCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [
                        SizedBox(height: 18, child: _placeholder()),
                        SizedBox(height: 160, child: _placeholder()),
                        SizedBox(height: 14, child: _placeholder()),
                      ],
                    ),
                  ),
          ),
      ],
    ),
  );

  Widget _placeholder() => CineShimmer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: AppDesign.of(context).surfaceElevated,
        borderRadius: BorderRadius.circular(12),
      ),
    ),
  );

  Widget _readHint() => ListenableBuilder(
    listenable: _readHintListenable,
    builder: (context, _) {
      final channel = _channel;
      if (channel == null || _favorites || _readHintDismissed) {
        return const SizedBox.shrink();
      }
      final cursor = controller.store.telegram
          .preference(channel.channelId)
          .lastReadMessageId;
      final canMarkAll =
          channel.topMessageId > 0 && cursor < channel.topMessageId;
      if (cursor <= 0 && (!canMarkAll || channel.unreadCount <= 0)) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            if (cursor > 0)
              CineFilterPill(
                label: tr('上次阅读'),
                icon: Icons.bookmark_border,
                onPressed: () => _locate(channel.channelId, cursor),
              ),
            const Spacer(),
            if (canMarkAll)
              TextButton(
                onPressed: () => channelAction(
                  context,
                  () => controller.markRead(channel, channel.topMessageId),
                ),
                child: Text(tr('全部标为已读')),
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: tr('关闭'),
              onPressed: () => setState(() => _readHintDismissed = true),
              icon: const Icon(Icons.close_rounded, size: 16),
            ),
          ],
        ),
      );
    },
  );

  Widget _body(double bottom, bool television) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ?widget.tabs,
      _filters(),
      _readHint(),
      Expanded(
        child: Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
                listenable: _feedListenable,
                builder: (context, _) => RefreshIndicator(
                  key: _viewportKey,
                  onRefresh: () => _load(refresh: true),
                  child: KeyedSubtree(
                    key: PageStorageKey((
                      channel: _selected,
                      filter: _filter,
                      favorites: _favorites,
                      query: _search.text,
                      hashtag: _hashtag,
                    )),
                    child: _timeline(bottom, television),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 8,
              bottom: math.max(12, bottom),
              child: ValueListenableBuilder(
                valueListenable: _showLatest,
                child: FloatingActionButton.small(
                  heroTag: null,
                  tooltip: tr('回到最新消息'),
                  onPressed: reselect,
                  child: const Icon(Icons.vertical_align_top_rounded),
                ),
                builder: (context, visible, child) => IgnorePointer(
                  ignoring: !visible,
                  child: AnimatedScale(
                    scale: visible ? 1 : .7,
                    duration: const Duration(milliseconds: 180),
                    child: AnimatedOpacity(
                      opacity: visible ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final television = AppScope.formFactorOf(context) == FormFactor.television;
    if (widget.embedded) {
      return _body(
        widget.bottomClearance ?? ShellMetrics.bottomClearanceOf(context),
        television,
      );
    }
    final channel = _channel;
    final blur = CoverBlurScope.of(context);
    return CinePageFrame(
      title: widget.root
          ? tr('频道')
          : channel == null
          ? tr('频道收藏')
          : channelTitle(controller, channel),
      back: !widget.root,
      search: _search,
      searchHint: tr('搜索频道消息'),
      actions: [
        ...widget.actions,
        if (blur != null && blur.enabled)
          CineRoundAction(
            icon: blur.mode == CoverBlur.off
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            label: tr('模糊媒体封面'),
            selected: blur.mode != CoverBlur.off,
            onPressed: blur.onToggle,
          ),
        if (channel != null && !widget.root)
          CineRoundAction(
            icon: Icons.more_horiz,
            label: tr('频道设置'),
            onPressed: () => showChannelSettings(context, controller, channel),
          ),
      ],
      body: (context, top, bottom, inset) => Padding(
        padding: EdgeInsets.fromLTRB(inset, top, inset, 0),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final accessible =
                controller.available &&
                _epoch == controller.store.profileEpoch &&
                controller.status.state == TelegramAuthState.authorized &&
                (_selected == null || _channel != null);
            return accessible
                ? _body(bottom, television)
                : CineEmptyState(
                    icon: Icons.lock_outline,
                    title: tr('频道不可访问，请返回目录刷新'),
                    description: '',
                    primaryAction: CineEmptyAction(
                      label: tr('刷新'),
                      onPressed: () =>
                          channelAction(context, controller.syncStatus),
                    ),
                  );
          },
        ),
      ),
    );
  }
}
