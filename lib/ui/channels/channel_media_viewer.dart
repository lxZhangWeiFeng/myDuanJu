import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_image_cache.dart';
import '../../telegram_models.dart';
import '../app_scope.dart';
import '../components/glass_surface.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import 'channel_video_player.dart';
import 'channel_widgets.dart';

Future<void> showChannelMediaViewer(
  BuildContext context,
  TelegramController controller,
  ChannelMessage message, {
  int index = 0,
  VoidCallback? onLocate,
}) async {
  if (message.media.isEmpty) return;
  await Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      fullscreenDialog: true,
      transitionDuration: Motion.of(context, const Duration(milliseconds: 220)),
      pageBuilder: (_, _, _) => ChannelMediaViewer(
        controller: controller,
        message: message,
        initialIndex: index,
        onLocate: onLocate,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class ChannelMediaViewer extends StatefulWidget {
  const ChannelMediaViewer({
    super.key,
    required this.controller,
    required this.message,
    this.initialIndex = 0,
    this.onLocate,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final int initialIndex;
  final VoidCallback? onLocate;
  @override
  State<ChannelMediaViewer> createState() => _ChannelMediaViewerState();
}

class _ChannelMediaViewerState extends State<ChannelMediaViewer> {
  late int _index = widget.message.media.isEmpty
      ? 0
      : widget.initialIndex.clamp(0, widget.message.media.length - 1);
  late final _pages = PageController(initialPage: _index);
  final _playerKey = GlobalKey<ChannelVideoPlayerState>();
  late final _epoch = widget.controller.store.profileEpoch;
  bool _chrome = true, _expanded = false, _zoomed = false, _closing = false;
  double _drag = 0;
  bool get _allowed =>
      widget.controller.available &&
      widget.controller.status.state == TelegramAuthState.authorized &&
      widget.controller.store.profileEpoch == _epoch &&
      !widget.controller.store.isChannelRestricted(widget.message.channelId) &&
      (widget.controller.store.telegram
                  .preference(widget.message.channelId)
                  .visibility !=
              ChannelVisibility.vault ||
          widget.controller.store.channelVaultUnlocked);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _warmImages();
  }

  void _warmImages() {
    if (!_allowed) return;
    final width = TelegramImageCache.quantizeWidth(
      ((MediaQuery.sizeOf(context).width -
                  MediaQuery.paddingOf(context).horizontal) *
              MediaQuery.devicePixelRatioOf(context))
          .round()
          .clamp(64, 1280),
    );
    for (final index in [
      _index,
      if (!AppScope.of(context).lowPower) ...[_index + 1, _index - 1],
    ]) {
      if (index < 0 || index >= widget.message.media.length) continue;
      final item = widget.message.media[index];
      if (item.kind != 'photo' || item.streamUrl.isEmpty) continue;
      precacheImage(
        TelegramImageCache.provider(
          item.streamUrl,
          width: width,
          thumbnail: false,
        ),
        context,
        onError: (error, stack) =>
            DiaryService.add('[Telegram] 相邻图片预加载失败：$error'),
      );
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  bool get _playingMedia {
    if (widget.message.media.isEmpty) return false;
    final media = widget.message.media[_index];
    return {'video', 'gif', 'audio', 'voice'}.contains(media.kind) ||
        media.kind == 'sticker' && media.mimeType.startsWith('video/');
  }

  void _close() {
    if (_closing || !mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    _closing = true;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (!_playingMedia) ...{
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_pages.hasClients) {
            _pages.previousPage(
              duration: Motion.of(context, Motion.short),
              curve: Curves.easeOut,
            );
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_pages.hasClients) {
            _pages.nextPage(
              duration: Motion.of(context, Motion.short),
              curve: Curves.easeOut,
            );
          }
        },
      },
      const SingleActivator(LogicalKeyboardKey.escape): _close,
    },
    child: Focus(
      onKeyEvent: (_, event) => _playingMedia
          ? _playerKey.currentState?.handleKeyEvent(event) ??
                KeyEventResult.ignored
          : KeyEventResult.ignored,
      child: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final message = widget.message;
          if (message.media.isEmpty) {
            return Material(
              color: Colors.black,
              child: SafeArea(
                child: Center(
                  child: TextButton(
                    onPressed: _close,
                    child: Text(tr('暂无媒体，关闭查看器')),
                  ),
                ),
              ),
            );
          }
          final media = message.media[_index];
          final playingMedia =
              {'video', 'gif', 'audio', 'voice'}.contains(media.kind) ||
              media.kind == 'sticker' && media.mimeType.startsWith('video/');
          final saved = widget.controller.isBookmarked(message);
          return Theme(
            data: AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark(),
            child: Material(
              color: Colors.black.withValues(
                alpha: (1 - _drag.abs() / 500).clamp(.3, 1),
              ),
              child: SafeArea(
                child: !_allowed
                    ? Center(
                        child: FilledButton(
                          onPressed: _close,
                          child: Text(tr('私密区已锁定')),
                        ),
                      )
                    : Stack(
                        children: [
                          Positioned.fill(
                            child: PageView.builder(
                              controller: _pages,
                              physics: _zoomed
                                  ? const NeverScrollableScrollPhysics()
                                  : null,
                              itemCount: message.media.length,
                              onPageChanged: (value) {
                                setState(() {
                                  _index = value;
                                  _zoomed = false;
                                  _drag = 0;
                                  _chrome = true;
                                });
                                _warmImages();
                              },
                              itemBuilder: (context, index) {
                                final item = message.media[index];
                                final key = ValueKey(
                                  '${message.channelId}:${message.id}:$index:${item.mediaKey}',
                                );
                                if (item.kind == 'document') {
                                  return Center(
                                    child: SingleChildScrollView(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 24,
                                        vertical: 96,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        spacing: 16,
                                        children: [
                                          const Icon(
                                            Icons.insert_drive_file_outlined,
                                            size: 72,
                                          ),
                                          Text(
                                            item.fileName.isEmpty
                                                ? tr('文件')
                                                : item.fileName,
                                            textAlign: TextAlign.center,
                                          ),
                                          Text(channelFileSize(item.fileSize)),
                                          FilledButton.icon(
                                            onPressed:
                                                widget
                                                    .controller
                                                    .store
                                                    .canDownload
                                                ? () => saveChannelMedia(
                                                    context,
                                                    widget.controller,
                                                    item,
                                                    private:
                                                        widget
                                                            .controller
                                                            .store
                                                            .telegram
                                                            .preference(
                                                              message.channelId,
                                                            )
                                                            .visibility ==
                                                        ChannelVisibility.vault,
                                                  )
                                                : null,
                                            icon: const Icon(
                                              Icons.download_outlined,
                                            ),
                                            label: Text(tr('保存原文件')),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }
                                if ({
                                      'video',
                                      'gif',
                                      'audio',
                                      'voice',
                                    }.contains(item.kind) ||
                                    item.kind == 'sticker' &&
                                        item.mimeType.startsWith('video/')) {
                                  if (index != _index) {
                                    return ChannelImage(
                                      url: item.thumbUrl,
                                      fit: BoxFit.contain,
                                      radius: 0,
                                    );
                                  }
                                  final audioOnly = {
                                    'audio',
                                    'voice',
                                  }.contains(item.kind);
                                  final player = ChannelVideoPlayer(
                                    key: _playerKey,
                                    controller: widget.controller,
                                    message: message,
                                    media: item,
                                    enableHorizontalGestures:
                                        message.media.length <= 1,
                                    onChromeChanged: (visible) {
                                      if (mounted &&
                                          index == _index &&
                                          _chrome != (audioOnly || visible)) {
                                        setState(
                                          () => _chrome = audioOnly || visible,
                                        );
                                      }
                                    },
                                    audioOnly: audioOnly,
                                  );
                                  return audioOnly
                                      ? Center(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 20,
                                            ),
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 560,
                                              ),
                                              child: player,
                                            ),
                                          ),
                                        )
                                      : player;
                                }
                                return _ChannelPhoto(
                                  key: key,
                                  active: index == _index,
                                  previewUrl: item.thumbUrl,
                                  url:
                                      item.kind == 'sticker' &&
                                          item.mimeType ==
                                              'application/x-tgsticker'
                                      ? item.thumbUrl
                                      : item.streamUrl,
                                  onTap: () =>
                                      setState(() => _chrome = !_chrome),
                                  onClose: _close,
                                  onZoom: (value) =>
                                      setState(() => _zoomed = value),
                                  onDrag: (value) =>
                                      setState(() => _drag = value),
                                );
                              },
                            ),
                          ),
                          if (_chrome)
                            Positioned(
                              top: 8,
                              left: 12,
                              right: 12,
                              child: GlassSurface(
                                playerStyle: true,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      children: [
                                        FocusRing(
                                          radius: 24,
                                          child: IconButton(
                                            autofocus: !playingMedia,
                                            tooltip: tr('关闭'),
                                            onPressed: _close,
                                            icon: const Icon(Icons.close),
                                          ),
                                        ),
                                        Expanded(
                                          child: Text(
                                            '${_index + 1} / ${message.media.length}',
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: tr('定位到原消息'),
                                          onPressed: widget.onLocate == null
                                              ? null
                                              : () {
                                                  _close();
                                                  widget.onLocate!();
                                                },
                                          icon: const Icon(Icons.format_quote),
                                        ),
                                        if (playingMedia) ...[
                                          IconButton(
                                            tooltip: tr('收藏'),
                                            onPressed: () {
                                              _playerKey.currentState
                                                  ?.notifyInteraction();
                                              channelAction(
                                                context,
                                                () => widget.controller.store
                                                    .setChannelBookmark(
                                                      message,
                                                      !saved,
                                                    ),
                                              );
                                            },
                                            icon: Icon(
                                              saved
                                                  ? Icons.star_rounded
                                                  : Icons.star_border_rounded,
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: tr('复制原文'),
                                            onPressed: () {
                                              _playerKey.currentState
                                                  ?.notifyInteraction();
                                              copyChannelText(
                                                context,
                                                message.text,
                                              );
                                            },
                                            icon: const Icon(
                                              Icons.copy_outlined,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (playingMedia && message.text.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          0,
                                          12,
                                          12,
                                        ),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxHeight: 160,
                                          ),
                                          child: SingleChildScrollView(
                                            child: InkWell(
                                              onTap: () {
                                                _playerKey.currentState
                                                    ?.notifyInteraction();
                                                setState(
                                                  () => _expanded = !_expanded,
                                                );
                                              },
                                              child: Text(
                                                message.text,
                                                maxLines: _expanded ? 12 : 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          if (_chrome && !playingMedia)
                            Positioned(
                              bottom: 8,
                              left: 12,
                              right: 12,
                              child: GlassSurface(
                                playerStyle: true,
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (message.text.isNotEmpty)
                                      InkWell(
                                        onTap: () => setState(
                                          () => _expanded = !_expanded,
                                        ),
                                        child: Text(
                                          message.text,
                                          maxLines: _expanded ? 12 : 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    Wrap(
                                      alignment: WrapAlignment.center,
                                      children: [
                                        TextButton.icon(
                                          onPressed:
                                              widget
                                                  .controller
                                                  .store
                                                  .canDownload
                                              ? () => saveChannelMedia(
                                                  context,
                                                  widget.controller,
                                                  media,
                                                  private:
                                                      widget
                                                          .controller
                                                          .store
                                                          .telegram
                                                          .preference(
                                                            message.channelId,
                                                          )
                                                          .visibility ==
                                                      ChannelVisibility.vault,
                                                )
                                              : null,
                                          icon: const Icon(
                                            Icons.download_outlined,
                                          ),
                                          label: Text(tr('保存原文件')),
                                        ),
                                        IconButton(
                                          tooltip: tr('收藏'),
                                          onPressed: () => channelAction(
                                            context,
                                            () => widget.controller.store
                                                .setChannelBookmark(
                                                  message,
                                                  !saved,
                                                ),
                                          ),
                                          icon: Icon(
                                            saved
                                                ? Icons.star_rounded
                                                : Icons.star_border_rounded,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: tr('复制原文'),
                                          onPressed: () => copyChannelText(
                                            context,
                                            message.text,
                                          ),
                                          icon: const Icon(Icons.copy_outlined),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _ChannelPhoto extends StatefulWidget {
  const _ChannelPhoto({
    super.key,
    required this.active,
    required this.url,
    required this.previewUrl,
    required this.onTap,
    required this.onClose,
    required this.onZoom,
    required this.onDrag,
  });
  final String url, previewUrl;
  final bool active;
  final VoidCallback onTap, onClose;
  final ValueChanged<bool> onZoom;
  final ValueChanged<double> onDrag;
  @override
  State<_ChannelPhoto> createState() => _ChannelPhotoState();
}

class _ChannelPhotoState extends State<_ChannelPhoto> {
  final _transform = TransformationController();
  final _pointers = <int>{};
  Offset? _origin;
  Offset _doubleTap = Offset.zero;
  double _drag = 0;
  bool _horizontal = false;
  double get _scale => _transform.value.getMaxScaleOnAxis();
  @override
  void didUpdateWidget(_ChannelPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _transform.value = Matrix4.identity();
      _drag = 0;
      _origin = null;
      _pointers.clear();
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _reset() {
    setState(() => _drag = 0);
    widget.onDrag(0);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      _pointers.add(event.pointer);
      _origin = _pointers.length == 1 && _scale <= 1.02
          ? event.localPosition
          : null;
      _horizontal = false;
    },
    onPointerMove: (event) {
      if (_pointers.length != 1 ||
          _origin == null ||
          _scale > 1.02 ||
          _horizontal) {
        return;
      }
      final delta = event.localPosition - _origin!;
      if (delta.dx.abs() > 10 && delta.dx.abs() > delta.dy.abs()) {
        _horizontal = true;
        return;
      }
      if (delta.dy.abs() > 10) {
        setState(() => _drag = delta.dy);
        widget.onDrag(_drag);
      }
    },
    onPointerUp: (event) {
      _pointers.remove(event.pointer);
      if (_drag.abs() > 90) {
        widget.onClose();
      } else {
        _reset();
      }
      _origin = null;
    },
    onPointerCancel: (event) {
      _pointers.remove(event.pointer);
      _origin = null;
      _reset();
    },
    child: GestureDetector(
      onTap: widget.onTap,
      onDoubleTapDown: (details) => _doubleTap = details.localPosition,
      onDoubleTap: () {
        final zooming = _scale <= 1.05;
        _transform.value = zooming
            ? (Matrix4.diagonal3Values(2.5, 2.5, 1)..setTranslationRaw(
                -_doubleTap.dx * 1.5,
                -_doubleTap.dy * 1.5,
                0,
              ))
            : Matrix4.identity();
        widget.onZoom(zooming);
      },
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        panEnabled: _scale > 1.02,
        onInteractionUpdate: (_) {
          final zoomed = _scale > 1.02;
          widget.onZoom(zoomed);
          setState(() {});
        },
        child: Transform.translate(
          offset: Offset(0, _drag),
          child: Center(
            child: ChannelImage(
              url: widget.url,
              previewUrl: widget.previewUrl,
              maxDecodeWidth: 1280,
              fit: BoxFit.contain,
              radius: 0,
            ),
          ),
        ),
      ),
    ),
  );
}
