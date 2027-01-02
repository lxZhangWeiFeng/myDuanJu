import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_language.dart';
import '../../boss_key.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/glass_surface.dart';
import '../player/playback_handle.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../widgets/focus_ring.dart';
import 'channel_widgets.dart';

class ChannelVideoPlayer extends StatefulWidget {
  const ChannelVideoPlayer({
    super.key,
    required this.controller,
    required this.message,
    required this.media,
    this.active = true,
    this.audioOnly = false,
    this.onCompleted,
    this.autoplay = true,
    this.enableVerticalGestures = true,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final ChannelMedia media;
  final bool active, audioOnly, autoplay, enableVerticalGestures;
  final VoidCallback? onCompleted;
  @override
  State<ChannelVideoPlayer> createState() => _ChannelVideoPlayerState();
}

class _ChannelVideoPlayerState extends State<ChannelVideoPlayer>
    with WidgetsBindingObserver {
  final _videoKey = GlobalKey<VideoState>();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _pendingCommands = <Future<void>>{};
  Player? _player;
  VideoController? _video;
  String _error = '';
  String? _openedUrl;
  double _dim = 0, _dragStart = 0;
  double? _seekPreview;
  bool _draggingSeek = false;
  late final _epoch = widget.controller.store.profileEpoch;
  bool _opening = false;
  bool _disposing = false, _pausing = false;
  bool _muted = false;
  bool _foreground = false, _routeVisible = false, _resumed = true;
  bool _fullscreen = false, _openAgain = false;
  ModalRoute<dynamic>? _fullscreenRoute;
  int _playEpoch = 0;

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

  bool get _canPlay =>
      !_disposing &&
      _allowed &&
      widget.active &&
      _resumed &&
      (_fullscreen
          ? _fullscreenRoute?.isCurrent ?? true
          : _foreground && _routeVisible);

  bool _currentOpen(int epoch) => mounted && _canPlay && epoch == _playEpoch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    bossKeyHidden.addListener(_pause);
    widget.controller.addListener(_permissionsChanged);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _foreground = ShellForeground.of(context);
    _routeVisible = ModalRoute.of(context)?.isCurrent ?? true;
    _syncPlayback();
  }

  void _syncPlayback() {
    if (!_canPlay) {
      _pause();
    } else if (_openedUrl != widget.media.streamUrl || _player == null) {
      _runPlayerCommand(_open);
    }
  }

  Future<void> _open() async {
    if (!mounted || !_canPlay) return;
    if (_opening) {
      _openAgain = true;
      return;
    }
    _opening = true;
    _openAgain = false;
    final epoch = _playEpoch;
    try {
      if (widget.media.streamUrl.isEmpty) {
        throw StateError(tr('媒体尚未就绪，请刷新后重试'));
      }
      final player = _player ??= createMediaKitPlayer();
      if (_subscriptions.isEmpty) {
        for (final stream in <Stream<dynamic>>[
          player.stream.position,
          player.stream.duration,
          player.stream.playing,
          player.stream.buffering,
          player.stream.rate,
          player.stream.volume,
        ]) {
          _subscriptions.add(
            stream.listen((_) {
              if (!mounted) return;
              if (player.state.playing && !_canPlay) _pause();
              MediaControls.instance.track(
                this,
                player.state.playing,
                _mediaCommand,
              );
              setState(() {});
            }),
          );
        }
        _subscriptions.add(
          player.stream.error.listen((error) {
            if (mounted) setState(() => _error = error);
          }),
        );
        _subscriptions.add(
          player.stream.completed.listen((complete) {
            if (complete && mounted && _canPlay) {
              widget.onCompleted?.call();
            }
          }),
        );
      }
      do {
        final media = widget.media;
        _openedUrl = null;
        _error = '';
        _seekPreview = null;
        _draggingSeek = false;
        _muted = media.kind == 'gif';
        if (!widget.audioOnly) _video ??= VideoController(player);
        await player.setVolume(_muted ? 0 : 100);
        if (!_currentOpen(epoch)) return;
        await player.setPlaylistMode(
          media.kind == 'gif' && widget.onCompleted == null
              ? PlaylistMode.single
              : PlaylistMode.none,
        );
        if (!_currentOpen(epoch)) return;
        await player.open(Media(media.streamUrl), play: false);
        if (!_currentOpen(epoch)) return;
        if (media.streamUrl != widget.media.streamUrl) continue;
        _openedUrl = media.streamUrl;
        if (widget.autoplay) {
          await player.play();
          if (!_currentOpen(epoch)) {
            if (mounted) _pause();
            return;
          }
        }
      } while (_currentOpen(epoch) && _openedUrl != widget.media.streamUrl);
    } catch (error) {
      if (_currentOpen(epoch)) setState(() => _error = '$error');
    } finally {
      _opening = false;
      if (mounted) setState(() {});
      if (mounted &&
          _canPlay &&
          _error.isEmpty &&
          (_openAgain || epoch == _playEpoch) &&
          _openedUrl != widget.media.streamUrl) {
        _runPlayerCommand(_open);
      }
    }
  }

  void _mediaCommand(MediaCommand command, Duration? position, {int? volume}) {
    final player = _player;
    if (player == null) return;
    switch (command) {
      case MediaCommand.pause:
        _pause();
      case MediaCommand.play:
        if (_canPlay) _runPlayerCommand(_play);
      case MediaCommand.toggle:
        if (_canPlay) _runPlayerCommand(_toggle);
      case MediaCommand.seek:
        if (_canPlay &&
            position != null &&
            player.state.duration > Duration.zero) {
          _runPlayerCommand(() => player.seek(position));
        }
      case MediaCommand.volume:
        if (_canPlay && volume != null) _setVolume(volume.toDouble());
      case MediaCommand.next:
      case MediaCommand.previous:
        break;
    }
  }

  void _pause() {
    _playEpoch++;
    final player = _player;
    if (player == null ||
        _disposing ||
        _pausing ||
        !player.state.playing && !_opening) {
      return;
    }
    _pausing = true;
    _runPlayerCommand(() async {
      try {
        await player.pause();
      } finally {
        _pausing = false;
      }
    });
  }

  void _playerFailure(Object failure, StackTrace stack) {
    DiaryService.add('[Telegram] 播放器操作失败：$failure');
    if (mounted && !_disposing) setState(() => _error = '$failure');
  }

  void _runPlayerCommand(Future<void> Function() action) {
    if (_disposing) return;
    late final Future<void> task;
    task = Future<void>.sync(action).catchError(_playerFailure).whenComplete(
      () {
        _pendingCommands.remove(task);
      },
    );
    _pendingCommands.add(task);
    unawaited(task);
  }

  Future<void> _play() async {
    if (!_canPlay) return;
    if (_openedUrl != widget.media.streamUrl) {
      await _open();
      if (!mounted || !_canPlay) return;
    }
    if (_opening || _openedUrl != widget.media.streamUrl) return;
    final epoch = _playEpoch;
    await _player!.play();
    if (mounted && !_currentOpen(epoch)) _pause();
  }

  Future<void> _toggle() async {
    if (!_canPlay) return;
    if (_player!.state.playing) {
      _pause();
    } else {
      await _play();
    }
  }

  void _setVolume(double volume) {
    setState(() => _muted = volume <= 0);
    _runPlayerCommand(() => _player!.setVolume(volume));
  }

  void _permissionsChanged() {
    if (!_canPlay) _pause();
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncPlayback();
  }

  @override
  void didUpdateWidget(ChannelVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_permissionsChanged);
      widget.controller.addListener(_permissionsChanged);
    }
    if (!widget.audioOnly && _player != null) {
      _video ??= VideoController(_player!);
    }
    if (!_canPlay) {
      _pause();
    } else if (oldWidget.media.streamUrl != widget.media.streamUrl ||
        _player == null ||
        _openedUrl != widget.media.streamUrl) {
      _runPlayerCommand(_open);
    } else if (!oldWidget.active && !_opening && widget.autoplay) {
      _runPlayerCommand(_play);
    }
  }

  void _previewSeek(double value) {
    final duration = _player!.state.duration.inMilliseconds.toDouble();
    if (duration <= 0) return;
    setState(() => _seekPreview = value.clamp(0, duration));
  }

  void _commitSeek() {
    final preview = _seekPreview;
    setState(() {
      _seekPreview = null;
      _draggingSeek = false;
    });
    if (preview != null &&
        _canPlay &&
        _player!.state.duration > Duration.zero) {
      _runPlayerCommand(
        () => _player!.seek(Duration(milliseconds: preview.round())),
      );
    }
  }

  @override
  void dispose() {
    _disposing = true;
    _playEpoch++;
    WidgetsBinding.instance.removeObserver(this);
    bossKeyHidden.removeListener(_pause);
    widget.controller.removeListener(_permissionsChanged);
    MediaControls.instance.release(this);
    final player = _player;
    _player = null;
    final subscriptions = _subscriptions.toList();
    final commands = _pendingCommands.toList();
    unawaited(
      (() async {
        try {
          await Future.wait<void>([
            ...commands,
            for (final subscription in subscriptions) subscription.cancel(),
          ]);
        } finally {
          await player?.dispose();
        }
      })().catchError(_playerFailure),
    );
    super.dispose();
  }

  Widget _controls(BuildContext controlsContext) {
    if (!widget.audioOnly && isFullscreen(controlsContext)) {
      _fullscreenRoute = ModalRoute.of(controlsContext);
      if (!_canPlay) _pause();
    }
    if (!_allowed) {
      return ColoredBox(
        color: Colors.black,
        child: Center(child: Text(tr('私密区已锁定'))),
      );
    }
    final player = _player!;
    final state = player.state;
    final duration = state.duration.inMilliseconds.toDouble();
    final position = _seekPreview ?? state.position.inMilliseconds.toDouble();
    return Align(
      alignment: Alignment.bottomCenter,
      child: GlassSurface(
        playerStyle: true,
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error.isNotEmpty)
              Text(_error, style: const TextStyle(color: Colors.white)),
            Row(
              children: [
                FocusRing(
                  radius: 24,
                  child: IconButton(
                    tooltip: tr(state.playing ? '暂停' : '播放'),
                    onPressed: _canPlay
                        ? () => _runPlayerCommand(_toggle)
                        : null,
                    icon: Icon(
                      state.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    label: channelDuration(position / 1000),
                    min: 0,
                    max: duration > 0 ? duration : 1,
                    value: position.clamp(0, duration > 0 ? duration : 1),
                    onChanged: duration <= 0 ? null : _previewSeek,
                    onChangeEnd: duration <= 0
                        ? null
                        : (value) {
                            _previewSeek(value);
                            _commitSeek();
                          },
                  ),
                ),
                Text(
                  '${channelDuration(position / 1000)} / ${channelDuration(state.duration.inSeconds.toDouble())}',
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                PopupMenuButton<double>(
                  tooltip: tr('播放速度'),
                  initialValue: state.rate,
                  onSelected: (rate) =>
                      _runPlayerCommand(() => player.setRate(rate)),
                  itemBuilder: (_) => [
                    for (final rate in [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0])
                      PopupMenuItem(value: rate, child: Text('$rate×')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('${state.rate}×'),
                  ),
                ),
                IconButton(
                  tooltip: tr(_muted ? '取消静音' : '静音'),
                  onPressed: () {
                    _setVolume(_muted ? 100 : 0);
                  },
                  icon: Icon(
                    _muted
                        ? Icons.volume_off_outlined
                        : Icons.volume_up_outlined,
                  ),
                ),
                IconButton(
                  tooltip: tr('保存原文件'),
                  onPressed: widget.controller.store.canDownload
                      ? () => saveChannelMedia(
                          context,
                          widget.controller,
                          widget.media,
                          private:
                              widget.controller.store.telegram
                                  .preference(widget.message.channelId)
                                  .visibility ==
                              ChannelVisibility.vault,
                        )
                      : null,
                  icon: const Icon(Icons.download_outlined),
                ),
                if (!widget.audioOnly)
                  IconButton(
                    tooltip: tr('全屏'),
                    onPressed: () => _videoKey.currentState?.toggleFullscreen(),
                    icon: const Icon(Icons.fullscreen_rounded),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return Center(child: Text(tr('私密区已锁定')));
    if (_player == null || !widget.audioOnly && _video == null) {
      return Center(
        child: _error.isEmpty
            ? const CircularProgressIndicator()
            : Text(_error),
      );
    }
    return Theme(
      data: ThemeData.dark(),
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.audioOnly)
              Center(
                child: Icon(
                  widget.media.kind == 'voice'
                      ? Icons.graphic_eq_rounded
                      : Icons.music_note_rounded,
                  size: 72,
                  color: Colors.white54,
                ),
              )
            else
              GestureDetector(
                onHorizontalDragStart: _player!.state.duration <= Duration.zero
                    ? null
                    : (_) {
                        _dragStart = _player!.state.position.inMilliseconds
                            .toDouble();
                        _draggingSeek = true;
                        _previewSeek(_dragStart);
                      },
                onHorizontalDragUpdate: _player!.state.duration <= Duration.zero
                    ? null
                    : (details) {
                        _dragStart += details.delta.dx * 250;
                        _previewSeek(_dragStart);
                      },
                onHorizontalDragEnd: _player!.state.duration <= Duration.zero
                    ? null
                    : (_) => _commitSeek(),
                onHorizontalDragCancel: _player!.state.duration <= Duration.zero
                    ? null
                    : () => setState(() {
                        _seekPreview = null;
                        _draggingSeek = false;
                      }),
                onVerticalDragUpdate: !widget.enableVerticalGestures
                    ? null
                    : (details) {
                        if (details.localPosition.dx <
                            MediaQuery.sizeOf(context).width / 2) {
                          setState(
                            () => _dim = (_dim + details.delta.dy / 400).clamp(
                              0,
                              .7,
                            ),
                          );
                        } else {
                          _setVolume(
                            (_player!.state.volume - details.delta.dy / 3)
                                .clamp(0, 100),
                          );
                        }
                      },
                child: Video(
                  key: _videoKey,
                  controller: _video!,
                  controls: (_) => Builder(builder: _controls),
                  resumeUponEnteringForegroundMode: false,
                  onEnterFullscreen: () async {
                    _fullscreen = true;
                    await defaultEnterNativeFullscreen();
                  },
                  onExitFullscreen: () async {
                    _fullscreen = false;
                    _fullscreenRoute = null;
                    await defaultExitNativeFullscreen();
                    if (mounted) _syncPlayback();
                  },
                ),
              ),
            if (widget.audioOnly) _controls(context),
            if (_draggingSeek && _seekPreview != null)
              IgnorePointer(
                child: Center(
                  child: GlassSurface(
                    playerStyle: true,
                    padding: const EdgeInsets.all(16),
                    child: Text(channelDuration(_seekPreview! / 1000)),
                  ),
                ),
              ),
            if (_dim > 0)
              IgnorePointer(
                child: ColoredBox(color: Colors.black.withValues(alpha: _dim)),
              ),
          ],
        ),
      ),
    );
  }
}
