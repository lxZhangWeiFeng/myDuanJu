import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/glass_surface.dart';
import '../widgets/focus_ring.dart';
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

class _ChannelReelsPageState extends State<ChannelReelsPage> {
  final _pages = PageController();
  late final _epoch = widget.controller.store.profileEpoch;
  late final _items = _videos(widget.messages);
  int _index = 0;
  bool _loading = false, _expanded = false;
  List<_Reel> _videos(List<ChannelMessage> messages) => [
    for (final message in messages)
      for (final (index, media) in message.media.indexed)
        if (media.kind == 'video' || media.kind == 'gif')
          (message: message, media: media, index: index),
  ];
  String _key(_Reel item) =>
      '${item.message.channelId}:${item.message.id}:${item.index}:${item.media.mediaKey}';
  @override
  void dispose() {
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
    });
    _loading = false;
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
        data: ThemeData.dark(),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Stack(
              children: [
                if (!allowed || _items.isEmpty)
                  Center(child: Text(tr(allowed ? '暂无视频' : '当前用户已变更，请重试')))
                else
                  PageView.builder(
                    controller: _pages,
                    scrollDirection: Axis.vertical,
                    itemCount: _items.length,
                    onPageChanged: (value) {
                      setState(() {
                        _index = value;
                        _expanded = false;
                      });
                      if (value >= _items.length - 3) unawaited(_more());
                    },
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      final locked =
                          store.isChannelRestricted(item.message.channelId) ||
                          store.telegram
                                      .preference(item.message.channelId)
                                      .visibility ==
                                  ChannelVisibility.vault &&
                              !store.channelVaultUnlocked;
                      if (locked) return Center(child: Text(tr('私密区已锁定')));
                      if (index != _index) {
                        return ChannelImage(
                          url: item.media.thumbUrl,
                          fit: BoxFit.contain,
                        );
                      }
                      final saved = widget.controller.bookmarks.any(
                        (bookmark) =>
                            bookmark.message.channelId ==
                                item.message.channelId &&
                            bookmark.message.id == item.message.id,
                      );
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(bottom: 144),
                            child: ChannelVideoPlayer(
                              key: ValueKey(_key(item)),
                              controller: widget.controller,
                              message: item.message,
                              media: item.media,
                              enableVerticalGestures: false,
                              onCompleted: () {
                                if (_index + 1 < _items.length) {
                                  unawaited(
                                    _pages.nextPage(
                                      duration: const Duration(
                                        milliseconds: 250,
                                      ),
                                      curve: Curves.easeOut,
                                    ),
                                  );
                                } else {
                                  unawaited(_more());
                                }
                              },
                            ),
                          ),
                          Positioned(
                            bottom: 12,
                            left: 16,
                            right: 16,
                            child: GlassSurface(
                              playerStyle: true,
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    onTap: () =>
                                        setState(() => _expanded = !_expanded),
                                    child: Text(
                                      item.message.text,
                                      maxLines: _expanded ? 10 : 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      Text('${index + 1} / ${_items.length}'),
                                      const Spacer(),
                                      IconButton(
                                        tooltip: tr('收藏'),
                                        onPressed: () => channelAction(
                                          context,
                                          () => store.setChannelBookmark(
                                            item.message,
                                            !saved,
                                          ),
                                        ),
                                        icon: Icon(
                                          saved
                                              ? Icons.star
                                              : Icons.star_outline,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: tr('保存原文件'),
                                        onPressed: store.canDownload
                                            ? () => saveChannelMedia(
                                                context,
                                                widget.controller,
                                                item.media,
                                                private:
                                                    store.telegram
                                                        .preference(
                                                          item
                                                              .message
                                                              .channelId,
                                                        )
                                                        .visibility ==
                                                    ChannelVisibility.vault,
                                              )
                                            : null,
                                        icon: const Icon(
                                          Icons.download_outlined,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                Positioned(
                  top: 8,
                  left: 12,
                  child: FocusRing(
                    radius: 24,
                    child: IconButton.filledTonal(
                      autofocus: true,
                      tooltip: tr('关闭'),
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
