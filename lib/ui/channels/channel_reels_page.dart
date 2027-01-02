import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../app_scope.dart';
import '../components/glass_surface.dart';
import 'channel_video_player.dart';
import 'channel_widgets.dart';

typedef _Reel = ({ChannelMessage message, ChannelMedia media, int index});

class ChannelReelsPage extends StatefulWidget {
  const ChannelReelsPage({
    super.key,
    required this.controller,
    required this.messages,
    this.loadMore,
  });
  final TelegramController controller;
  final List<ChannelMessage> messages;
  final Future<List<ChannelMessage>> Function()? loadMore;
  @override
  State<ChannelReelsPage> createState() => _ChannelReelsPageState();
}

class _ChannelReelsPageState extends State<ChannelReelsPage>
    with WidgetsBindingObserver {
  final _pages = PageController();
  late final _epoch = widget.controller.store.profileEpoch;
  late final _items = _videos(widget.messages);
  int _index = 0, _stableIndex = 0, _targetIndex = 0;
  bool _loading = false, _expanded = false, _scrolling = false;
  bool _resumed = true, _routeVisible = true, _firstFrame = false;
  bool _closing = false, _chromeVisible = true;
  String _prefetched = '';
  DateTime? _lastWheel;
  Drag? _drag;

  List<_Reel> _videos(List<ChannelMessage> messages) => [
    for (final message in messages)
      for (final (index, media) in message.media.indexed)
        if (media.kind == 'video' || media.kind == 'gif')
          (message: message, media: media, index: index),
  ];

  String _key(_Reel item) =>
      '${item.message.channelId}:${item.message.id}:${item.index}:${item.media.mediaKey}';

  bool _locked(_Reel item) {
    final store = widget.controller.store;
    return store.isChannelRestricted(item.message.channelId) ||
        store.telegram.preference(item.message.channelId).visibility ==
                ChannelVisibility.vault &&
            !store.channelVaultUnlocked;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  void _close() {
    if (_closing || !mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    _closing = true;
    Navigator.of(context).maybePop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.of(context)?.isCurrent ?? true;
    if (_routeVisible == visible) return;
    _routeVisible = visible;
    if (!visible) {
      _cancelPrefetch();
    } else {
      _prefetchNext();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_resumed == resumed) return;
    setState(() => _resumed = resumed);
    if (!resumed) {
      _cancelPrefetch();
    } else {
      _prefetchNext();
    }
  }

  void _cancelPrefetch() {
    _prefetched = '';
    unawaited(widget.controller.cancelMediaPrefetch());
  }

  void _prefetchNext() {
    if (!_firstFrame ||
        _scrolling ||
        !_resumed ||
        !_routeVisible ||
        _stableIndex + 1 >= _items.length) {
      return;
    }
    final next = _items[_stableIndex + 1];
    if (_locked(next) || next.media.mediaKey == _prefetched) return;
    _prefetched = next.media.mediaKey;
    unawaited(widget.controller.prefetchMedia(_prefetched));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelPrefetch();
    _drag?.cancel();
    _pages.dispose();
    super.dispose();
  }

  Future<void> _more() async {
    if (_loading || widget.loadMore == null) return;
    _loading = true;
    await channelAction(context, () async {
      final incoming = _videos(await widget.loadMore!());
      if (!mounted || widget.controller.store.profileEpoch != _epoch) return;
      final keys = _items.map(_key).toSet();
      setState(
        () => _items.addAll(incoming.where((item) => keys.add(_key(item)))),
      );
      _prefetchNext();
    });
    _loading = false;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _cancelPrefetch();
      setState(() => _scrolling = true);
    } else if (notification is ScrollEndNotification) {
      final next = _pages.hasClients
          ? (_pages.page ?? _index.toDouble()).round().clamp(
              0,
              _items.length - 1,
            )
          : _index;
      setState(() {
        if (_stableIndex != next) {
          _expanded = false;
          _firstFrame = false;
        }
        _index = next;
        _stableIndex = next;
        _targetIndex = next;
        _scrolling = false;
      });
      _prefetchNext();
    }
    return false;
  }

  void _turn(int delta) {
    if (!_pages.hasClients || _items.isEmpty) return;
    final target = (_targetIndex + delta).clamp(0, _items.length - 1);
    if (target == _targetIndex) return;
    _targetIndex = target;
    unawaited(
      _pages.animateToPage(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      ),
    );
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    final now = DateTime.now();
    if (_lastWheel != null &&
        now.difference(_lastWheel!) < const Duration(milliseconds: 400)) {
      return;
    }
    _lastWheel = now;
    _turn(event.scrollDelta.dy > 0 ? 1 : -1);
  }

  void _next() {
    if (_index + 1 < _items.length) {
      unawaited(
        _pages.nextPage(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    } else {
      unawaited(_more());
    }
  }

  Widget _chrome(BuildContext context, ChannelVideoPlayerState player) {
    final item = _items[_stableIndex];
    final store = widget.controller.store;
    final saved = widget.controller.isBookmarked(item.message);
    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black54, Colors.transparent],
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 16, 32),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: tr('关闭'),
                      onPressed: _close,
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const Spacer(),
                    GlassSurface(
                      playerStyle: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Text('${_stableIndex + 1} / ${_items.length}'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            padding: const EdgeInsets.fromLTRB(16, 72, 72, 12),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.message.text.isNotEmpty)
                    InkWell(
                      onTap: () {
                        player.notifyInteraction();
                        setState(() => _expanded = !_expanded);
                      },
                      child: Text(
                        item.message.text,
                        maxLines: _expanded ? 10 : 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  const SizedBox(height: 12),
                  player.progressBar(compact: true),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 8,
          bottom: MediaQuery.paddingOf(context).bottom + 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: tr('收藏'),
                onPressed: () {
                  player.notifyInteraction();
                  channelAction(
                    context,
                    () => store.setChannelBookmark(item.message, !saved),
                  );
                },
                icon: Icon(
                  saved ? Icons.star_rounded : Icons.star_border_rounded,
                ),
              ),
              IconButton(
                tooltip: tr('保存原文件'),
                onPressed: store.canDownload
                    ? () {
                        player.notifyInteraction();
                        saveChannelMedia(
                          context,
                          widget.controller,
                          item.media,
                          private:
                              store.telegram
                                  .preference(item.message.channelId)
                                  .visibility ==
                              ChannelVisibility.vault,
                        );
                      }
                    : null,
                icon: const Icon(Icons.download_outlined),
              ),
              IconButton(
                tooltip: tr(player.muted ? '取消静音' : '静音'),
                onPressed: player.toggleMuted,
                icon: Icon(
                  player.muted
                      ? Icons.volume_off_outlined
                      : Icons.volume_up_outlined,
                ),
              ),
              TextButton(
                onPressed: player.cycleRate,
                child: Text('${player.playbackRate}×'),
              ),
              IconButton(
                tooltip: tr(
                  player.videoFit == BoxFit.contain ? '铺满画面' : '自适应画面',
                ),
                onPressed: player.toggleFit,
                icon: Icon(
                  player.videoFit == BoxFit.contain
                      ? Icons.crop_free
                      : Icons.fit_screen,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final store = widget.controller.store;
      final allowed =
          widget.controller.available &&
          widget.controller.status.state == TelegramAuthState.authorized &&
          store.profileEpoch == _epoch;
      return Theme(
        data: AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark(),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            autofocus: true,
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              final key = event.logicalKey;
              if (key == LogicalKeyboardKey.pageDown ||
                  key == LogicalKeyboardKey.pageUp ||
                  key == LogicalKeyboardKey.channelUp ||
                  key == LogicalKeyboardKey.channelDown) {
                final down =
                    key == LogicalKeyboardKey.pageDown ||
                    key == LogicalKeyboardKey.channelDown;
                _turn(down ? 1 : -1);
                return KeyEventResult.handled;
              }
              if (AppScope.formFactorOf(context) == FormFactor.television &&
                  !_chromeVisible &&
                  (key == LogicalKeyboardKey.arrowDown ||
                      key == LogicalKeyboardKey.arrowUp)) {
                _turn(key == LogicalKeyboardKey.arrowDown ? 1 : -1);
                return KeyEventResult.handled;
              }
              if (key == LogicalKeyboardKey.escape) {
                _close();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Listener(
              onPointerSignal: _wheel,
              child: !allowed || _items.isEmpty
                  ? SafeArea(
                      child: Column(
                        children: [
                          Align(
                            alignment: Alignment.topLeft,
                            child: IconButton(
                              tooltip: tr('关闭'),
                              onPressed: _close,
                              icon: const Icon(Icons.arrow_back),
                            ),
                          ),
                          Expanded(
                            child: Center(
                              child: Text(tr(allowed ? '暂无视频' : '当前用户已变更，请重试')),
                            ),
                          ),
                        ],
                      ),
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragStart: (details) {
                        if (!_pages.hasClients) return;
                        _drag?.cancel();
                        _drag = _pages.position.drag(
                          details,
                          () => _drag = null,
                        );
                      },
                      onVerticalDragUpdate: (details) => _drag?.update(details),
                      onVerticalDragEnd: (details) => _drag?.end(details),
                      onVerticalDragCancel: () => _drag?.cancel(),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          NotificationListener<ScrollNotification>(
                            onNotification: _onScroll,
                            child: IgnorePointer(
                              child: PageView.builder(
                                controller: _pages,
                                scrollDirection: Axis.vertical,
                                itemCount: _items.length,
                                onPageChanged: (value) {
                                  _index = value;
                                  _targetIndex = value;
                                  if (value >= _items.length - 3) {
                                    unawaited(_more());
                                  }
                                },
                                itemBuilder: (context, index) {
                                  final item = _items[index];
                                  return _locked(item)
                                      ? Center(child: Text(tr('私密区已锁定')))
                                      : ChannelImage(
                                          url: item.media.thumbUrl,
                                          fit: BoxFit.contain,
                                          radius: 0,
                                        );
                                },
                              ),
                            ),
                          ),
                          Offstage(
                            offstage: _scrolling,
                            child: ChannelVideoPlayer(
                              controller: widget.controller,
                              message: _items[_stableIndex].message,
                              media: _items[_stableIndex].media,
                              active: !_scrolling && _resumed,
                              showChrome: false,
                              enableVerticalGestures: false,
                              enableFullscreen: false,
                              onChromeChanged: (visible) =>
                                  _chromeVisible = visible,
                              chromeBuilder: _chrome,
                              onFirstFrame: () {
                                _firstFrame = true;
                                _prefetchNext();
                              },
                              onCompleted: _next,
                            ),
                          ),
                          if (_locked(_items[_stableIndex]) && !_scrolling)
                            SafeArea(
                              child: Align(
                                alignment: Alignment.topLeft,
                                child: IconButton(
                                  tooltip: tr('关闭'),
                                  onPressed: _close,
                                  icon: const Icon(Icons.arrow_back),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      );
    },
  );
}
