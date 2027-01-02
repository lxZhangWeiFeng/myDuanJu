import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_language.dart';
import '../../android_exo_player.dart';
import '../../boss_key.dart';
import '../../diary_service.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/glass_surface.dart';
import '../app_scope.dart';
import '../player/playback_handle.dart';
import '../player/player_video.dart';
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
    this.enableHorizontalGestures = true,
    this.enableFullscreen = true,
    this.onChromeChanged,
    this.onFirstFrame,
    this.onClose,
    this.showChrome = true,
    this.initialFit = BoxFit.contain,
    this.chromeBuilder,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final ChannelMedia media;
  final bool active,
      audioOnly,
      autoplay,
      enableVerticalGestures,
      enableHorizontalGestures,
      enableFullscreen;
  final VoidCallback? onCompleted, onFirstFrame, onClose;
  final ValueChanged<bool>? onChromeChanged;
  final bool showChrome;
  final BoxFit initialFit;
  final Widget Function(BuildContext, ChannelVideoPlayerState)? chromeBuilder;
  static final _activeStates = <ChannelVideoPlayerState>{};

  static Future<void> disposeForAppExit() async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (_activeStates.isNotEmpty) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      try {
        await Future.wait([
          for (final state in _activeStates.toList())
            state._disposePlayer().catchError((Object _) {}),
        ]).timeout(remaining);
      } on TimeoutException {
        break;
      }
    }
  }

  @override
  State<ChannelVideoPlayer> createState() => ChannelVideoPlayerState();
}

class ChannelVideoPlayerState extends State<ChannelVideoPlayer>
    with WidgetsBindingObserver {
  final _videoKey = GlobalKey<VideoState>();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _pendingCommands = <Future<void>>{};
  Future<void> _commandQueue = Future.value();
  final _wakelock = Wakelock();
  final _surfaceRevision = ValueNotifier(0);
  final _controlsRevision = ValueNotifier(0);
  late Listenable _exoSurfaceListenable = Listenable.merge([
    widget.controller,
    _surfaceRevision,
  ]);
  Player? _player;
  VideoController? _video;
  String _error = '';
  String? _openedUrl;
  double _dim = 0, _dragStart = 0, _dragPosition = 0, _dragVolume = 100;
  bool _draggingVolume = false;
  late BoxFit _fit = widget.initialFit;
  Timer? _chromeTimer, _hudTimer;
  bool _chrome = true, _rateMenuOpen = false, _adjusting = false;
  double? _boostRate;
  double _restoreVolume = 100;
  String _hudText = '';
  IconData? _hudIcon;
  double? _hudPercent;
  Offset _doubleTapPosition = Offset.zero;

  bool get muted => _muted;
  double get playbackRate => _player?.state.rate ?? 1.0;
  BoxFit get videoFit => _fit;
  double? _seekPreview;
  bool _draggingSeek = false;
  late final _epoch = widget.controller.store.profileEpoch;
  bool _opening = false;
  bool _disposing = false, _pausing = false, _userPaused = false;
  bool _muted = false, _userMuted = false;
  bool _hasFrame = false, _mediaKitSawZero = false;
  Duration _mediaKitOpeningPosition = Duration.zero;
  Stopwatch? _startup;
  bool _foreground = false, _routeVisible = false, _resumed = true;
  bool _fullscreen = false, _togglingFullscreen = false, _openAgain = false;
  bool _notifiersDisposed = false;
  ModalRoute<dynamic>? _fullscreenRoute;
  int _playEpoch = 0;
  bool? _trackedPlaying;
  Future<void>? _disposal;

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
          : _foreground && (_routeVisible || _rateMenuOpen));

  bool _currentOpen(int epoch) => mounted && _canPlay && epoch == _playEpoch;

  @override
  void initState() {
    super.initState();
    ChannelVideoPlayer._activeStates.add(this);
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
    _hasFrame = false;
    _startup = Stopwatch()..start();
    _openAgain = false;
    final epoch = _playEpoch;
    try {
      if (widget.media.streamUrl.isEmpty) {
        throw StateError(tr('媒体尚未就绪，请刷新后重试'));
      }
      final preferences = widget.controller.store.playbackPreferences;
      final player = _player ??= createAppPlayer(
        preferences,
        television: AppScope.formFactorOf(context) == FormFactor.television,
        profile: PlaybackProfile.channel,
      );
      if (_subscriptions.isEmpty) {
        for (final stream in <Stream<dynamic>>[
          player.stream.position,
          player.stream.duration,
          player.stream.buffer,
          player.stream.playing,
          player.stream.buffering,
          player.stream.rate,
          player.stream.volume,
        ]) {
          _subscriptions.add(
            stream.listen((_) {
              if (!mounted || _disposing) return;
              if (player.state.playing && !_canPlay) _pause();
              if (identical(stream, player.stream.position) &&
                  player.platform is! AndroidExoPlayer &&
                  !_opening) {
                final pos = player.state.position;
                if (!_mediaKitSawZero &&
                    (_mediaKitOpeningPosition <=
                            const Duration(milliseconds: 250) ||
                        pos <= const Duration(milliseconds: 250))) {
                  _mediaKitSawZero = true;
                }
                if (_mediaKitSawZero && pos > Duration.zero) {
                  _markFrame();
                }
              }
              if (!widget.audioOnly &&
                  _canPlay &&
                  (player.state.playing || player.state.buffering)) {
                _wakelock.enable();
              } else {
                _wakelock.disable();
              }
              if (_trackedPlaying != player.state.playing) {
                _trackedPlaying = player.state.playing;
                MediaControls.instance.track(
                  this,
                  player.state.playing,
                  _mediaCommand,
                );
              }
              _muted = player.state.volume <= 0;
              if (!player.state.playing || player.state.buffering) {
                _setChrome(true);
              }
              _scheduleChromeHide();
              _controlsRevision.value++;
            }),
          );
        }
        final platform = player.platform;
        if (platform is AndroidExoPlayer) {
          platform.hasVideoFrame.addListener(_exoFrameChanged);
        }
        _subscriptions.add(
          player.stream.videoParams.listen((params) {
            if (!mounted || _disposing) return;
            _update(() {});
          }),
        );
        _subscriptions.add(
          player.stream.error.listen((error) {
            if (mounted && !_disposing) {
              _updateControls(() => _error = error);
              _setChrome(true);
            }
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
        _hasFrame = false;
        _mediaKitSawZero = false;
        _mediaKitOpeningPosition = player.state.position;
        _startup = Stopwatch()..start();
        _endBoost();
        _openedUrl = null;
        _error = '';
        _seekPreview = null;
        _draggingSeek = false;
        _userPaused = !widget.autoplay;
        _muted = media.kind == 'gif' || _userMuted;
        if (!widget.audioOnly) {
          _video ??= createAppVideoController(player, preferences);
        }
        await player.setVolume(_muted ? 0 : _restoreVolume);
        if (!_currentOpen(epoch)) return;
        await player.setPlaylistMode(
          media.kind == 'gif' && widget.onCompleted == null
              ? PlaylistMode.single
              : PlaylistMode.none,
        );
        if (!_currentOpen(epoch)) return;
        final platform = player.platform;
        if (platform is NativePlayer) {
          await platform.setProperty('demuxer-lavf-probesize', '1048576');
          await platform.setProperty('demuxer-lavf-analyzeduration', '1');
          if (!_currentOpen(epoch)) return;
        }
        _openedUrl = media.streamUrl;
        if (widget.autoplay) _pauseBackgroundPlayback();
        await player.open(Media(media.streamUrl), play: widget.autoplay);
        if (!_currentOpen(epoch)) {
          _openedUrl = null;
          if (mounted) {
            if (!_canPlay) _pause();
            _openAgain = _canPlay;
          }
          return;
        }
        if (media.streamUrl != widget.media.streamUrl) continue;
      } while (_currentOpen(epoch) && _openedUrl != widget.media.streamUrl);
    } catch (error) {
      if (_currentOpen(epoch)) {
        _openedUrl = null;
        _update(() => _error = '$error');
      }
    } finally {
      _opening = false;
      final platform = _player?.platform;
      if (mounted &&
          !_disposing &&
          platform is AndroidExoPlayer &&
          platform.hasVideoFrame.value) {
        _markFrame();
      }
      if (mounted && !_disposing) {
        _update(() {});
        _scheduleChromeHide();
      }
      if (mounted &&
          _canPlay &&
          _openedUrl != widget.media.streamUrl &&
          (_openAgain || _error.isEmpty && epoch == _playEpoch)) {
        _runPlayerCommand(_open);
      }
    }
  }

  void _exoFrameChanged() {
    if (_opening || _disposing) return;
    if ((_player?.platform as AndroidExoPlayer?)?.hasVideoFrame.value == true) {
      _markFrame();
    }
  }

  void _markFrame() {
    if (_hasFrame || _openedUrl != widget.media.streamUrl || _disposing) return;
    _hasFrame = true;
    DiaryService.add(
      '[Telegram] 首帧已就绪 engine=${_player!.platform.runtimeType} elapsed=${_startup?.elapsedMilliseconds}ms',
    );
    _startup?.stop();
    _controlsRevision.value++;
    widget.onFirstFrame?.call();
  }

  void _pauseBackgroundPlayback() {
    final session = AppScope.maybeOf(context)?.backgroundPlayback?.session;
    if (session != null && !session.paused) session.pause();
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
    _endBoost();
    _setChrome(true);
    _playEpoch++;
    _wakelock.disable();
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

  void _update(VoidCallback update) {
    if (!mounted || _disposing) return;
    setState(update);
    _surfaceRevision.value++;
    _controlsRevision.value++;
  }

  void _updateControls(VoidCallback update) {
    if (_disposing || _notifiersDisposed) return;
    update();
    _controlsRevision.value++;
  }

  void _playerFailure(Object failure, StackTrace stack) {
    DiaryService.add('[Telegram] 播放器操作失败：$failure');
    if (mounted && !_disposing) {
      _update(() => _error = '$failure');
      _setChrome(true);
    }
  }

  void _runPlayerCommand(Future<void> Function() action) {
    if (_disposing) return;
    late final Future<void> task;
    task = _commandQueue
        .then((_) async {
          if (_disposing) return;
          await action();
        })
        .catchError(_playerFailure)
        .whenComplete(() {
          _pendingCommands.remove(task);
        });
    _commandQueue = task;
    _pendingCommands.add(task);
    unawaited(task);
  }

  Future<void> _play() async {
    if (!_canPlay) return;
    _userPaused = false;
    if (_openedUrl != widget.media.streamUrl) {
      await _open();
      if (!mounted || !_canPlay) return;
    }
    if (_opening || _openedUrl != widget.media.streamUrl) return;
    final epoch = _playEpoch;
    _pauseBackgroundPlayback();
    if (_player!.state.completed) {
      await _player!.seek(Duration.zero);
      if (!mounted || !_currentOpen(epoch)) return;
    }
    await _player!.play();
    if (mounted && !_currentOpen(epoch)) _pause();
  }

  Future<void> _toggle() async {
    if (!_canPlay) return;
    if (_player == null) {
      await _open();
      return;
    }
    if (_player!.state.playing) {
      _userPaused = true;
      _pause();
    } else {
      await _play();
    }
  }

  void _setVolume(double volume) {
    if (_player == null || !_canPlay) return;
    final next = volume.clamp(0.0, 100.0);
    if (next > 0) _restoreVolume = next;
    _updateControls(() {
      _userMuted = next <= 0;
      _muted = _userMuted;
    });
    _runPlayerCommand(() => _player!.setVolume(next));
  }

  void toggleMuted() {
    _setVolume(_muted ? _restoreVolume : 0);
    _interact();
  }

  void notifyInteraction() => _interact();

  void cycleRate() {
    if (_player == null || !_canPlay) return;
    const rates = [1.0, 1.25, 1.5, 2.0];
    final next = rates.firstWhere(
      (rate) => rate > _player!.state.rate,
      orElse: () => rates.first,
    );
    _interact();
    _runPlayerCommand(() => _player!.setRate(next));
  }

  void toggleFit() {
    _fit = _fit == BoxFit.contain ? BoxFit.cover : BoxFit.contain;
    _update(() {});
    _interact();
  }

  void _permissionsChanged() {
    if (!_canPlay) _pause();
    if (mounted) _update(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncPlayback();
  }

  @override
  void didUpdateWidget(ChannelVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media.streamUrl != widget.media.streamUrl) {
      _playEpoch++;
      _hasFrame = false;
      _mediaKitSawZero = false;
      _error = '';
      _seekPreview = null;
      _draggingSeek = false;
      _userPaused = !widget.autoplay;
      _endBoost();
      _chromeTimer?.cancel();
      _chromeTimer = null;
      _chrome = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_disposing) widget.onChromeChanged?.call(true);
      });
    }
    if (!oldWidget.audioOnly && widget.audioOnly) _setChrome(true);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_permissionsChanged);
      widget.controller.addListener(_permissionsChanged);
      _exoSurfaceListenable = Listenable.merge([
        widget.controller,
        _surfaceRevision,
      ]);
    }
    if (!widget.audioOnly && _player != null) {
      _video ??= createAppVideoController(
        _player!,
        widget.controller.store.playbackPreferences,
      );
    }
    if (!_canPlay) {
      _pause();
    } else if (oldWidget.media.streamUrl != widget.media.streamUrl ||
        _player == null ||
        _openedUrl != widget.media.streamUrl) {
      _runPlayerCommand(_open);
    } else if (!oldWidget.active &&
        !_opening &&
        widget.autoplay &&
        !_userPaused) {
      _runPlayerCommand(_play);
    } else if (!oldWidget.active && _opening) {
      _openAgain = true;
    }
  }

  void _previewSeek(double value) {
    final duration = _player!.state.duration.inMilliseconds.toDouble();
    if (duration <= 0) return;
    _interact();
    _updateControls(() => _seekPreview = value.clamp(0, duration));
  }

  void _commitSeek() {
    final preview = _seekPreview;
    _updateControls(() {
      _seekPreview = null;
      _draggingSeek = false;
    });
    _scheduleChromeHide();
    if (preview != null &&
        _canPlay &&
        _player!.state.duration > Duration.zero) {
      _runPlayerCommand(
        () => _player!.seek(Duration(milliseconds: preview.round())),
      );
    }
  }

  void _disposeNotifiersIfSafe() {
    if (_notifiersDisposed || _fullscreen) return;
    _notifiersDisposed = true;
    _surfaceRevision.dispose();
    _controlsRevision.dispose();
  }

  @override
  void dispose() {
    final route = _fullscreenRoute;
    if (route != null && route.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    unawaited(_disposePlayer().catchError(_playerFailure));
    _disposeNotifiersIfSafe();
    super.dispose();
  }

  Future<void> _disposePlayer() => _disposal ??= _releasePlayer();

  Future<void> _releasePlayer() async {
    _disposing = true;
    _chromeTimer?.cancel();
    _hudTimer?.cancel();
    _playEpoch++;
    _wakelock.disable();
    WidgetsBinding.instance.removeObserver(this);
    bossKeyHidden.removeListener(_pause);
    widget.controller.removeListener(_permissionsChanged);
    MediaControls.instance.release(this);
    final player = _player;
    final platform = player?.platform;
    if (platform is AndroidExoPlayer) {
      platform.hasVideoFrame.removeListener(_exoFrameChanged);
    }
    final subscriptions = _subscriptions.toList();
    final commands = _pendingCommands.toList();
    try {
      await Future.wait<void>([
        ...commands,
        for (final subscription in subscriptions) subscription.cancel(),
      ]);
    } finally {
      try {
        await player?.dispose();
      } finally {
        ChannelVideoPlayer._activeStates.remove(this);
      }
    }
  }

  Future<void> _toggleFullscreen() async {
    if (!widget.enableFullscreen ||
        widget.audioOnly ||
        _disposing ||
        _togglingFullscreen ||
        _player == null) {
      return;
    }
    if (_player!.platform is! AndroidExoPlayer) {
      _togglingFullscreen = true;
      try {
        await _videoKey.currentState?.toggleFullscreen();
      } finally {
        _togglingFullscreen = false;
      }
      return;
    }
    if (_fullscreen) {
      final navigator = _fullscreenRoute?.navigator;
      if (navigator != null && _fullscreenRoute!.isActive) {
        await navigator.maybePop();
      }
      return;
    }
    final darkTheme = AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark();
    final route = MaterialPageRoute<void>(
      builder: (context) {
        _fullscreenRoute = ModalRoute.of(context);
        return Theme(
          data: darkTheme,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: ListenableBuilder(
                listenable: _exoSurfaceListenable,
                builder: (context, _) => _exoSurface(context),
              ),
            ),
          ),
        );
      },
    );
    _togglingFullscreen = true;
    _fullscreen = true;
    _updateControls(() {});
    try {
      await defaultEnterNativeFullscreen();
      if (!mounted || _disposing) return;
      _togglingFullscreen = false;
      await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      _togglingFullscreen = false;
      _fullscreen = false;
      _fullscreenRoute = null;
      await defaultExitNativeFullscreen();
      if (_disposing) {
        _disposeNotifiersIfSafe();
      } else if (mounted) {
        _updateControls(() {});
        _syncPlayback();
      }
    }
  }

  Widget _exoSurface(BuildContext context) {
    if (_disposing) return const SizedBox.shrink();
    final player = _player!;
    if (!_allowed) return Center(child: Text(tr('私密区已锁定')));
    final params = player.state.videoParams;
    final width = params.dw ?? widget.media.width;
    final height = params.dh ?? widget.media.height;
    final rotation = params.rotate ?? 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: SizedBox.expand(
            child: FittedBox(
              fit: _fit,
              child: SizedBox(
                width: width > 0 && height > 0
                    ? (rotation % 180 == 0 ? width : height).toDouble()
                    : 16,
                height: width > 0 && height > 0
                    ? (rotation % 180 == 0 ? height : width).toDouble()
                    : 9,
                child: ExoVideoTexture(
                  platform: player.platform as AndroidExoPlayer,
                  rotation: rotation,
                ),
              ),
            ),
          ),
        ),
        _controls(context),
      ],
    );
  }

  void _setChrome(bool visible) {
    if (widget.audioOnly) visible = true;
    if (visible) {
      _chromeTimer?.cancel();
      _chromeTimer = null;
    }
    if (_disposing || _chrome == visible) return;
    _chrome = visible;
    _controlsRevision.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_disposing &&
          _chrome == visible &&
          (!widget.audioOnly || visible)) {
        widget.onChromeChanged?.call(visible);
      }
    });
  }

  void _scheduleChromeHide() {
    final state = _player?.state;
    if (widget.audioOnly ||
        state == null ||
        !state.playing ||
        state.buffering ||
        _opening ||
        _error.isNotEmpty ||
        _draggingSeek ||
        _seekPreview != null ||
        _rateMenuOpen ||
        _adjusting ||
        _boostRate != null ||
        !_canPlay) {
      _chromeTimer?.cancel();
      _chromeTimer = null;
      return;
    }
    if (!_chrome || _chromeTimer != null) return;
    _chromeTimer = Timer(const Duration(seconds: 3), () {
      _chromeTimer = null;
      if (mounted && !_disposing) _setChrome(false);
    });
  }

  void _interact() {
    _chromeTimer?.cancel();
    _chromeTimer = null;
    _setChrome(true);
    _scheduleChromeHide();
  }

  void _toggleChrome() {
    final state = _player?.state;
    if (state == null ||
        !state.playing ||
        state.buffering ||
        _opening ||
        _error.isNotEmpty ||
        _draggingSeek ||
        _rateMenuOpen) {
      _interact();
      return;
    }
    _chromeTimer?.cancel();
    _chromeTimer = null;
    _setChrome(!_chrome);
    _scheduleChromeHide();
  }

  void _showHud(String text, {IconData? icon, double? percent}) {
    _hudTimer?.cancel();
    _updateControls(() {
      _hudText = text;
      _hudIcon = icon;
      _hudPercent = percent;
    });
    _hudTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted && !_disposing) _updateControls(() => _hudText = '');
    });
  }

  void _seekBy(Duration delta) {
    if (_player == null || !_canPlay) return;
    final state = _player!.state;
    if (state.duration <= Duration.zero) return;
    final target = (state.position + delta).inMilliseconds.clamp(
      0,
      state.duration.inMilliseconds,
    );
    _interact();
    _showHud(
      '${delta.isNegative ? '-' : '+'}${channelDuration(delta.inSeconds.abs().toDouble())}',
      icon: delta.isNegative ? Icons.replay_10 : Icons.forward_10,
    );
    _runPlayerCommand(() => _player!.seek(Duration(milliseconds: target)));
  }

  void _startBoost() {
    if (_player == null ||
        !_canPlay ||
        _boostRate != null ||
        !_player!.state.playing) {
      return;
    }
    _boostRate = _player!.state.rate;
    _interact();
    _runPlayerCommand(() => _player!.setRate(2));
    if (!_disposing && !_notifiersDisposed) _controlsRevision.value++;
  }

  void _endBoost() {
    final rate = _boostRate;
    if (rate == null) return;
    _boostRate = null;
    if (!_disposing && _player != null) {
      _runPlayerCommand(() => _player!.setRate(rate));
    }
    if (!_disposing && !_notifiersDisposed) _controlsRevision.value++;
    if (mounted && !_disposing) _scheduleChromeHide();
  }

  KeyEventResult handleKeyEvent(KeyEvent event) {
    if (!_canPlay || _player == null || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null &&
        (focused.widget is EditableText ||
            focused.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final television =
        mounted && AppScope.formFactorOf(context) == FormFactor.television;
    if (key == LogicalKeyboardKey.space) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      _interact();
      _runPlayerCommand(_toggle);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (television) return KeyEventResult.ignored;
      _seekBy(const Duration(seconds: -5));
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (television) return KeyEventResult.ignored;
      _seekBy(const Duration(seconds: 5));
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      if (television) return KeyEventResult.ignored;
      final volume =
          (_player!.state.volume + (key == LogicalKeyboardKey.arrowUp ? 5 : -5))
              .clamp(0.0, 100.0);
      _setVolume(volume);
      _interact();
      _showHud(tr('音量'), icon: Icons.volume_up, percent: volume / 100);
    } else if (key == LogicalKeyboardKey.keyM) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      toggleMuted();
    } else if (key == LogicalKeyboardKey.keyF &&
        widget.enableFullscreen &&
        !widget.audioOnly) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      unawaited(_toggleFullscreen().catchError(_playerFailure));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _gestures(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        Focus.of(context).requestFocus();
        _toggleChrome();
      },
      onDoubleTapDown: (details) => _doubleTapPosition = details.localPosition,
      onDoubleTap: () {
        if (!_canPlay || _player == null || constraints.maxWidth <= 0) return;
        final ratio = _doubleTapPosition.dx / constraints.maxWidth;
        if (ratio < .3) {
          _seekBy(const Duration(seconds: -10));
        } else if (ratio > .7) {
          _seekBy(const Duration(seconds: 10));
        } else {
          _interact();
          _showHud(
            tr(_player!.state.playing ? '暂停' : '播放'),
            icon: _player!.state.playing ? Icons.pause : Icons.play_arrow,
          );
          _runPlayerCommand(_toggle);
        }
      },
      onLongPressStart: (_) => _startBoost(),
      onLongPressEnd: (_) => _endBoost(),
      onLongPressCancel: _endBoost,
      onHorizontalDragStart: !widget.enableHorizontalGestures
          ? null
          : (_) {
              if (!_canPlay ||
                  _player == null ||
                  _player!.state.duration <= Duration.zero) {
                return;
              }
              _dragStart = _player!.state.position.inMilliseconds.toDouble();
              _dragPosition = _dragStart;
              _draggingSeek = true;
              _previewSeek(_dragStart);
            },
      onHorizontalDragUpdate: !widget.enableHorizontalGestures
          ? null
          : (details) {
              if (!_draggingSeek || _player == null) return;
              final maxMs = _player!.state.duration.inMilliseconds.toDouble();
              if (maxMs <= 0) return;
              _dragStart = (_dragStart + details.delta.dx * 250).clamp(
                0.0,
                maxMs,
              );
              _previewSeek(_dragStart);
            },
      onHorizontalDragEnd: !widget.enableHorizontalGestures
          ? null
          : (_) {
              if (!_draggingSeek) return;
              _commitSeek();
            },
      onHorizontalDragCancel: !widget.enableHorizontalGestures
          ? null
          : () {
              _updateControls(() {
                _seekPreview = null;
                _draggingSeek = false;
              });
              _scheduleChromeHide();
            },
      onVerticalDragStart: !widget.enableVerticalGestures
          ? null
          : (details) {
              if (!_canPlay || _player == null) return;
              _adjusting = true;
              _draggingVolume =
                  details.localPosition.dx >= constraints.maxWidth / 2;
              _dragVolume = _player!.state.volume;
              _interact();
            },
      onVerticalDragUpdate: !widget.enableVerticalGestures
          ? null
          : (details) {
              if (!_canPlay || !_adjusting || _player == null) return;
              if (!_draggingVolume) {
                _dim = (_dim + details.delta.dy / 400).clamp(0, .7);
                _showHud(
                  tr('亮度'),
                  icon: Icons.brightness_6_outlined,
                  percent: 1 - _dim / .7,
                );
              } else {
                _dragVolume = (_dragVolume - details.delta.dy / 3).clamp(
                  0.0,
                  100.0,
                );
                _setVolume(_dragVolume);
                _showHud(
                  tr('音量'),
                  icon: Icons.volume_up_outlined,
                  percent: _dragVolume / 100,
                );
              }
            },
      onVerticalDragEnd: !widget.enableVerticalGestures
          ? null
          : (_) => _endAdjustment(),
      onVerticalDragCancel: !widget.enableVerticalGestures
          ? null
          : _endAdjustment,
      child: const SizedBox.expand(),
    ),
  );

  void _endAdjustment() {
    _adjusting = false;
    _scheduleChromeHide();
  }

  Widget progressBar({bool compact = false}) {
    final state = _player!.state;
    final duration = state.duration.inMilliseconds.toDouble();
    final max = duration > 0 ? duration : 1.0;
    final position = (_seekPreview ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: compact ? 2 : 3,
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: compact ? 4 : 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      ),
      child: Slider(
        label: channelDuration(position / 1000),
        max: max,
        value: position,
        secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
          0.0,
          max,
        ),
        onChangeStart: duration <= 0 || !_canPlay
            ? null
            : (_) {
                _dragPosition = state.position.inMilliseconds.toDouble();
                _draggingSeek = true;
                _interact();
              },
        onChanged: duration <= 0 || !_canPlay ? null : _previewSeek,
        onChangeEnd: duration <= 0 || !_canPlay
            ? null
            : (value) {
                _previewSeek(value);
                _commitSeek();
              },
      ),
    );
  }

  Widget _downloadButton() => IconButton(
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
  );

  Widget _retry() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: GlassSurface(
        playerStyle: true,
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr('播放失败'),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(_error, maxLines: 4, overflow: TextOverflow.ellipsis),
            TextButton.icon(
              onPressed: _canPlay
                  ? () {
                      _interact();
                      _runPlayerCommand(_open);
                    }
                  : null,
              icon: const Icon(Icons.refresh),
              label: Text(tr('重试')),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _controls(BuildContext controlsContext) => Theme(
    data: AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark(),
    child: Focus(
      autofocus: widget.active,
      onKeyEvent: (_, event) => handleKeyEvent(event),
      child: ListenableBuilder(
        listenable: _controlsRevision,
        child: Builder(builder: _gestures),
        builder: (context, gestures) => _buildControls(context, gestures!),
      ),
    ),
  );
  Widget _buildControls(BuildContext controlsContext, Widget gestures) {
    if (_disposing) return const SizedBox.shrink();
    if (!widget.audioOnly &&
        _player!.platform is! AndroidExoPlayer &&
        isFullscreen(controlsContext)) {
      _fullscreenRoute = ModalRoute.of(controlsContext);
      if (!_canPlay) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_disposing && !_canPlay) _pause();
        });
      }
    }
    if (!_allowed) {
      return ColoredBox(
        color: Colors.black,
        child: Center(child: Text(tr('私密区已锁定'))),
      );
    }
    final state = _player!.state;
    final position = _seekPreview ?? state.position.inMilliseconds.toDouble();
    final delta = (position - _dragPosition) / 1000;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!_hasFrame && widget.media.thumbUrl.isNotEmpty)
          IgnorePointer(
            child: ChannelImage(
              url: widget.media.thumbUrl,
              fit: _fit,
              radius: 0,
            ),
          ),
        if (_dim > 0)
          IgnorePointer(
            child: ColoredBox(color: Colors.black.withValues(alpha: _dim)),
          ),
        gestures,
        if ((_opening || state.buffering) && _error.isEmpty)
          const IgnorePointer(
            child: Center(child: CircularProgressIndicator()),
          ),
        if (_error.isNotEmpty) _retry(),
        if (widget.chromeBuilder != null)
          ExcludeFocus(
            excluding: !_chrome,
            child: IgnorePointer(
              ignoring: !_chrome,
              child: AnimatedOpacity(
                opacity: _chrome ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: widget.chromeBuilder!(controlsContext, this),
              ),
            ),
          )
        else if (widget.showChrome)
          Align(
            alignment: Alignment.bottomCenter,
            child: ExcludeFocus(
              excluding: !_chrome,
              child: IgnorePointer(
                ignoring: !_chrome,
                child: AnimatedOpacity(
                  opacity: _chrome ? 1 : 0,
                  duration: const Duration(milliseconds: 220),
                  child: SafeArea(
                    top: false,
                    child: GlassSurface(
                      playerStyle: true,
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              FocusRing(
                                radius: 24,
                                child: IconButton(
                                  tooltip: tr(state.playing ? '暂停' : '播放'),
                                  onPressed: _canPlay
                                      ? () {
                                          _interact();
                                          _runPlayerCommand(_toggle);
                                        }
                                      : null,
                                  icon: Icon(
                                    state.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                ),
                              ),
                              Expanded(child: progressBar()),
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
                                onOpened: () {
                                  _rateMenuOpen = true;
                                  _interact();
                                },
                                onCanceled: () {
                                  _rateMenuOpen = false;
                                  _interact();
                                },
                                onSelected: (rate) {
                                  _rateMenuOpen = false;
                                  _interact();
                                  _runPlayerCommand(
                                    () => _player!.setRate(rate),
                                  );
                                },
                                itemBuilder: (_) => [
                                  for (final rate in [
                                    .5,
                                    .75,
                                    1.0,
                                    1.25,
                                    1.5,
                                    1.75,
                                    2.0,
                                  ])
                                    PopupMenuItem(
                                      value: rate,
                                      child: Text('$rate×'),
                                    ),
                                ],
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Text('${state.rate}×'),
                                ),
                              ),
                              IconButton(
                                tooltip: tr(_muted ? '取消静音' : '静音'),
                                onPressed: toggleMuted,
                                icon: Icon(
                                  _muted
                                      ? Icons.volume_off_outlined
                                      : Icons.volume_up_outlined,
                                ),
                              ),
                              _downloadButton(),
                              IconButton(
                                tooltip: tr(
                                  _fit == BoxFit.contain ? '铺满画面' : '自适应画面',
                                ),
                                onPressed: toggleFit,
                                icon: Icon(
                                  _fit == BoxFit.contain
                                      ? Icons.crop_free
                                      : Icons.fit_screen,
                                ),
                              ),
                              if (widget.enableFullscreen)
                                IconButton(
                                  tooltip: tr(_fullscreen ? '退出全屏' : '全屏'),
                                  onPressed:
                                      _togglingFullscreen ||
                                          _fullscreen &&
                                              _fullscreenRoute == null
                                      ? null
                                      : () => unawaited(
                                          _toggleFullscreen().catchError(
                                            _playerFailure,
                                          ),
                                        ),
                                  icon: Icon(
                                    _fullscreen
                                        ? Icons.fullscreen_exit_rounded
                                        : Icons.fullscreen_rounded,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        IgnorePointer(
          child: Center(
            child: AnimatedOpacity(
              opacity: _draggingSeek || _hudText.isNotEmpty ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: GlassSurface(
                playerStyle: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 14,
                ),
                child: _draggingSeek && _seekPreview != null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${channelDuration(position / 1000)} / ${channelDuration(state.duration.inSeconds.toDouble())}',
                          ),
                          Text(
                            '${delta < 0 ? '-' : '+'}${channelDuration(delta.abs())}',
                          ),
                        ],
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_hudIcon != null) ...[
                            Icon(_hudIcon),
                            const SizedBox(width: 10),
                          ],
                          Text(_hudText),
                          if (_hudPercent case final percent?) ...[
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 72,
                              child: LinearProgressIndicator(value: percent),
                            ),
                            const SizedBox(width: 10),
                            Text('${(percent * 100).round()}%'),
                          ],
                        ],
                      ),
              ),
            ),
          ),
        ),
        if (_boostRate != null)
          Positioned(
            top: MediaQuery.paddingOf(controlsContext).top + 72,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: GlassSurface(
                  playerStyle: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Text(tr('2.0× 倍速播放中')),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _audioBar(BuildContext context) => Focus(
    autofocus: widget.active,
    onKeyEvent: (_, event) => handleKeyEvent(event),
    child: ListenableBuilder(
      listenable: _controlsRevision,
      builder: (context, _) {
        final state = _player?.state;
        final colors = Theme.of(context).colorScheme;
        return Container(
          height: 88,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              IconButton.filled(
                tooltip: tr(state?.playing == true ? '暂停' : '播放'),
                onPressed: !_canPlay
                    ? null
                    : () {
                        _interact();
                        _runPlayerCommand(_toggle);
                      },
                icon:
                    _opening ||
                        state == null && _error.isEmpty ||
                        state?.buffering == true
                    ? SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.onPrimary,
                        ),
                      )
                    : Icon(
                        state?.playing == true ? Icons.pause : Icons.play_arrow,
                      ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.media.fileName.isEmpty
                          ? tr(widget.media.kind == 'voice' ? '语音消息' : '音频与附件')
                          : widget.media.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (_error.isNotEmpty)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              tr('播放失败'),
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                          TextButton(
                            onPressed: _canPlay
                                ? () => _runPlayerCommand(_open)
                                : null,
                            child: Text(tr('重试')),
                          ),
                        ],
                      )
                    else if (state != null) ...[
                      SizedBox(height: 24, child: progressBar(compact: true)),
                      Text(
                        '${channelDuration((_seekPreview ?? state.position.inMilliseconds.toDouble()) / 1000)} / ${channelDuration(state.duration.inSeconds.toDouble())}',
                        style: TextStyle(
                          fontSize: 10,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              TextButton(
                onPressed: state == null ? null : cycleRate,
                style: TextButton.styleFrom(
                  minimumSize: const Size(42, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: Text('${state?.rate ?? 1.0}×'),
              ),
              _downloadButton(),
              if (widget.onClose != null)
                IconButton(
                  tooltip: tr('收起音频'),
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return ColoredBox(
        color: Colors.black,
        child: Center(child: Text(tr('私密区已锁定'))),
      );
    }
    if (widget.audioOnly) {
      return Align(
        alignment: Alignment.center,
        child: GestureDetector(onTap: _toggleChrome, child: _audioBar(context)),
      );
    }
    if (_player == null ||
        _player!.platform is! AndroidExoPlayer && _video == null) {
      return Theme(
        data: AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark(),
        child: _error.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _retry(),
      );
    }
    return Theme(
      data: AppScope.maybeOf(context)?.darkTheme ?? ThemeData.dark(),
      child: ColoredBox(
        color: Colors.black,
        child: _player!.platform is AndroidExoPlayer
            ? _exoSurface(context)
            : Video(
                key: _videoKey,
                controller: _video!,
                fit: _fit,
                controls: (_) => Builder(builder: _controls),
                resumeUponEnteringForegroundMode: false,
                onEnterFullscreen: () async {
                  _fullscreen = true;
                  _updateControls(() {});
                  await defaultEnterNativeFullscreen();
                },
                onExitFullscreen: () async {
                  _fullscreen = false;
                  _fullscreenRoute = null;
                  await defaultExitNativeFullscreen();
                  if (mounted && !_disposing) {
                    _updateControls(() {});
                    _syncPlayback();
                  }
                },
              ),
      ),
    );
  }
}
