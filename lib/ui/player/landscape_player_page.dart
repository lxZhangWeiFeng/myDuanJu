import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart'
    show WindowListener, windowManager;

import '../../app_device.dart';
import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../detail/season_strip.dart';
import '../downloads/download_actions.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/follow_button.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'episode_grid.dart';
import 'fade_presence.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_chrome.dart';
import 'player_home_button.dart';
import 'player_input.dart';
import 'player_lock.dart';
import 'player_progress.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'seek_preview.dart';
import 'subtitle_overlay.dart';
import 'swipe_controls.dart';
import 'window_fullscreen.dart';

enum _Panel { episodes, settings, speed, quality, fit }

class LandscapePlayerPage extends StatefulWidget {
  const LandscapePlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onMiniWindow,
    this.followSensor = true,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final bool followSensor;
  final VoidCallback? onMiniWindow;

  @override
  State<LandscapePlayerPage> createState() => _LandscapePlayerPageState();
}

class _LandscapePlayerPageState extends State<LandscapePlayerPage>
    with
        WidgetsBindingObserver,
        SingleTickerProviderStateMixin,
        WindowListener {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _lockOverlayKey = GlobalKey<PlayerLockOverlayState>();
  late final _tabs = TabController(length: 2, initialIndex: 1, vsync: this);
  final _selection = EpisodeDownloadSelection();
  Set<int> get _selected => _selection.indexes;
  Player? _bound;
  int? _boundGeneration;
  Timer? _hideTimer;
  Timer? _tapTimer;
  int _tapSide = 0;
  Timer? _streakTimer;
  Timer? _seekTimer;
  Timer? _hintTimer;
  String _hint = '';
  bool? _full;
  bool? _windowFullscreen;
  bool _observingWindow = false;
  bool _ownedWindowFullscreen = false;
  bool get _fullscreen =>
      desktopPlatform ? _windowFullscreen == true : _full == true;
  bool _visible = true;
  bool get _selecting => _selection.active;
  bool _holding = false;
  bool _dragging = false;
  bool _casting = false;
  double? _seekValue;
  double? _seekTarget;
  int _streak = 0;
  _Panel? _panel;

  PlaybackSession get _session => widget.handle.session;

  bool _canApplyTap(int generation) =>
      mounted &&
      generation == _session.videoGeneration &&
      !_session.exiting &&
      !_session.locked &&
      !_casting &&
      _panel == null;

  void _cancelTap() {
    _tapTimer?.cancel();
    _tapTimer = null;
    _tapSide = 0;
  }

  void _miniWindow() {
    _cancelTap();
    widget.onMiniWindow?.call();
  }

  Future<void> _cast() async {
    if (!mounted || _casting || _session.exiting || _session.locked) return;
    _cancelTap();
    _casting = true;
    try {
      await startCast(context, _session);
    } finally {
      _casting = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb &&
        desktopPlatform &&
        defaultTargetPlatform != TargetPlatform.windows) {
      windowManager.addListener(this);
      _observingWindow = true;
      unawaited(_readFullscreen());
    }
    if (widget.onFullscreen == null && widget.followSensor) {
      unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.auto));
    }
    _session.addListener(_bind);
    _tabs.addListener(_tabChanged);
    _bind();
    _scheduleHide();
  }

  Future<void> _readFullscreen() async {
    try {
      final full = await windowManager.isFullScreen();
      if (mounted && _windowFullscreen == null) {
        setState(() => _windowFullscreen = full);
      }
    } catch (_) {}
  }

  @override
  void onWindowEnterFullScreen() {
    if (!mounted) return;
    setState(() => _windowFullscreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    if (!mounted) return;
    setState(() {
      _windowFullscreen = false;
      _ownedWindowFullscreen = false;
    });
  }

  void _tabChanged() => setState(() => _selection.reset());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (full == _full) return;
    _cancelTap();
    _full = full;
    _panel = null;
    if (full) _selection.reset();
    _visible = true;
    _scheduleHide();
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_observingWindow) windowManager.removeListener(this);
    _session.removeListener(_bind);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _seekTimer?.cancel();
    _hintTimer?.cancel();
    _tabs.dispose();
    if (_holding) _session.endBoost();
    if (_ownedWindowFullscreen) unawaited(setWindowFullScreen(false));
    if (widget.onFullscreen == null) {
      unawaited(AppDevice.releaseOrientation());
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    _selection.invalidate(context, _session.detail);
    if (_boundGeneration != _session.videoGeneration) {
      _cancelTap();
      _boundGeneration = _session.videoGeneration;
      _streakTimer?.cancel();
      _streak = 0;
      _dragging = false;
      _endSeek();
    }
    final player = _session.player;
    if (identical(player, _bound)) {
      _refresh();
      return;
    }
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
        }
      }),
    );
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
    for (final changes in [stream.duration, stream.buffering]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _refresh();
  }

  void _refresh() {
    if (_session.exiting) return;
    if (mounted) setState(() {});
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  bool get _pinned =>
      !_session.store.playbackPreferences.autoHideControls ||
      _session.paused ||
      !_session.ready ||
      _session.awaitingFirstFrame ||
      _dragging ||
      _panel != null;

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _pinned || !_visible) return;
      setState(() => _visible = false);
    });
  }

  void _show() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_pinned) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  void _lock() {
    if (_holding) _pressEnd();
    _hideTimer?.cancel();
    _cancelTap();
    _streakTimer?.cancel();
    _streak = 0;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _panel = null);
    _session.setLocked(true);
    _say(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    _say(tr('已解锁'));
  }

  void _tapUp(TapUpDetails details, double width, bool full) {
    if (_session.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
      return;
    }
    if (!_canApplyTap(_session.videoGeneration)) return;
    final preferences = _session.store.playbackPreferences;
    final tapToPause = !desktopPlatform && preferences.tapToPause;
    final x = details.localPosition.dx;
    final side = !preferences.doubleTapSeek
        ? 0
        : x < width / 4
        ? -1
        : x > width * 3 / 4
        ? 1
        : 0;
    if (_streak != 0) {
      if (side == _streak.sign) return _streakTap(side);
      setState(_commitStreak);
    }
    if (tapToPause && side == 0) {
      _tapTimer?.cancel();
      _session.togglePlayback();
      _show();
      return;
    }
    if (_tapTimer?.isActive ?? false) {
      _tapTimer!.cancel();
      if (side == _tapSide) {
        if (side == 0) {
          _session.togglePlayback();
        } else {
          _startStreak(side);
        }
        return;
      }
    }
    _tapSide = side;
    final generation = _session.videoGeneration;
    _tapTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_canApplyTap(generation)) return;
      if (tapToPause) {
        _session.togglePlayback();
        _show();
      } else {
        _toggleControls();
      }
    });
  }

  void _startStreak(int side) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    _armStreak();
  }

  void _streakTap(int side) {
    _streak += side;
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(_commitStreak);
    });
    setState(() {});
  }

  void _commitStreak() {
    _streakTimer?.cancel();
    final steps = _streak;
    _streak = 0;
    final state = _session.player.state;
    if (steps == 0 || !_session.ready || state.duration <= Duration.zero) {
      return;
    }
    final target = (state.position.inMilliseconds + steps * 10000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _pressStart() {
    if (!_session.ready || _session.locked) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    setState(() => _holding = true);
  }

  void _pressEnd() {
    if (!_holding) return;
    _session.endBoost();
    setState(() => _holding = false);
  }

  void _toggleFullscreen() {
    _cancelTap();
    if (!_fullscreen && widget.onFullscreen != null && _full != true) {
      widget.onFullscreen!();
      return;
    }
    if (desktopPlatform) {
      final next = !_fullscreen;
      setState(() {
        _windowFullscreen = next;
        _ownedWindowFullscreen = next;
      });
      unawaited(setWindowFullScreen(next));
    } else {
      unawaited(
        AppDevice.setPlayerOrientation(
          _fullscreen
              ? PlayerOrientation.portrait
              : PlayerOrientation.landscape,
        ),
      );
    }
  }

  void _back() {
    if (_session.locked) {
      _lockOverlayKey.currentState?.reveal();
      _say(tr('已锁定，点击锁图标解锁'));
      return;
    }
    if (_panel != null) {
      setState(() => _panel = null);
      _scheduleHide();
    } else if (_selecting) {
      _select(false);
    } else if (_fullscreen) {
      _toggleFullscreen();
    }
  }

  void _openPanel(_Panel panel) {
    _cancelTap();
    _hideTimer?.cancel();
    setState(() => _panel = panel);
  }

  void _closePanel() {
    _cancelTap();
    setState(() => _panel = null);
    _scheduleHide();
  }

  void _select(bool selecting) =>
      setState(() => _selection.reset(selecting ? _session.detail : null));

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openRoutes() {
    _cancelTap();
    _hideTimer?.cancel();
    return showPlaybackRoutes(context, _session).whenComplete(() {
      if (mounted) _scheduleHide();
    });
  }

  Future<void> _openSettings() {
    _cancelTap();
    _hideTimer?.cancel();
    return showPlayerSheet(
      context,
      (_) => PlaybackSettings(session: _session, onFailure: _saveFailed),
    ).whenComplete(() {
      if (mounted) _scheduleHide();
    });
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  void _download() {
    final detail = _session.detail;
    final episodes = _selection.resolve(context, detail);
    _select(false);
    if (episodes == null || episodes.isEmpty) return;
    unawaited(downloadEpisodes(context, widget.store, detail, episodes));
  }

  @override
  Widget build(BuildContext context) {
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    final theme = Theme.of(context);
    final dark = playerTheme(context);
    final video = Theme(
      data: dark,
      child: Builder(builder: (context) => _video(context, full)),
    );
    return DesktopPlayerShortcuts(
      controller: _inputs,
      repeatSeek: false,
      child: PopScope(
        canPop:
            !_fullscreen && !_selecting && _panel == null && !_session.locked,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: full
              ? AppTheme.systemBars(Brightness.dark)
              : AppTheme.systemBars(theme.brightness),
          child: full
              ? Scaffold(backgroundColor: Colors.black, body: video)
              : Scaffold(
                  backgroundColor: theme.colorScheme.surface,
                  body: Column(
                    children: [
                      SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                          child: ClipRRect(
                            borderRadius: playerPanelRadius,
                            child: AspectRatio(
                              aspectRatio: 16 / 9,
                              child: video,
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: _details(context)),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _video(BuildContext context, bool full) {
    return MouseRegion(
      onHover: (_) => _show(),
      child: PlayerPointerRegion(
        controller: _inputs,
        enabled: _panel == null,
        child: _videoBody(context, full),
      ),
    );
  }

  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.video,
    onHint: _say,
    onFullscreen: _toggleFullscreen,
  );

  Widget _videoBody(BuildContext context, bool full) {
    final session = _session;
    final locked = session.locked;
    final visible = !locked && (_visible || _pinned);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: PlayerVideo(
            key: ValueKey(session.player),
            handle: widget.handle,
            player: session.player,
            fit: session.videoFit,
          ),
        ),
        DanmakuOverlay(
          controller: session.danmaku,
          video: session.videoSize,
          fit: session.videoFit,
          style: session.danmakuStyle,
        ),
        SwipeControls(
          session: session,
          enabled: !locked,
          levels: full && session.store.playbackPreferences.swipeLevels,
          episodes: full && session.store.playbackPreferences.swipeEpisodes,
          edgeGuard: full,
          child: LayoutBuilder(
            builder: (context, constraints) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: locked
                  ? null
                  : (details) => _tapUp(details, constraints.maxWidth, full),
              onLongPressStart: locked ? null : (_) => _pressStart(),
              onLongPressEnd: locked ? null : (_) => _pressEnd(),
              onLongPressCancel: locked ? null : _pressEnd,
            ),
          ),
        ),
        FadePresence(
          duration: Motion.medium,
          child: session.ready && !session.awaitingFirstFrame && session.stalled
              ? PlayerLoading(session: session, buffering: true)
              : null,
        ),
        FadePresence(
          duration: Motion.short,
          child: session.loading || session.awaitingFirstFrame
              ? PlayerLoading(session: session)
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlayerFailure(
              session: session,
              error: error,
              padding: EdgeInsets.only(top: 56, bottom: full ? 108 : 0),
            ),
            null => null,
          },
        ),
        FadePresence(
          scaleFrom: .9,
          child: _streak != 0 ? _streakBadge() : null,
        ),
        FadePresence(
          scaleFrom: .9,
          child: _dragging
              ? IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.3),
                    child: _seekBubble(_seekValue ?? 0),
                  ),
                )
              : null,
        ),
        RepaintBoundary(
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: Motion.of(context, Motion.medium),
              curve: Motion.standard,
              child: Listener(
                onPointerDown: (_) => _scheduleHide(),
                child: ExcludeFocus(
                  excluding: !visible || _panel != null,
                  child: ExcludeSemantics(
                    excluding: !visible || _panel != null,
                    child: _controls(context, full: full, visible: visible),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (full && !visible && session.store.playbackPreferences.progressLine)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 2,
            child: RepaintBoundary(
              child: IgnorePointer(child: _thinProgress(context)),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          top: full ? 24 : 12,
          child: FadePresence(
            child: session.boosting
                ? Center(
                    child: PlayerBoostBadge(
                      session: session,
                      holding: _holding,
                      onSay: _say,
                    ),
                  )
                : null,
          ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            left: 12,
            right: 12,
            bottom: full ? 120 : 64,
            child: PlayerSaveWarning(
              message: warning,
              retry: session.saveProgress,
            ),
          ),
        if (full)
          PlayerDrawer(
            onClose: _closePanel,
            child: _panel == null ? null : _panelContent(_panel!),
          ),
        FadePresence(
          duration: Motion.medium,
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: PlayerHud(child: Text(_hint)),
                  ),
                ),
        ),
        if (!locked) PlaybackNoticeCapsule(session: _session),
        PlayerLockOverlay(
          key: _lockOverlayKey,
          locked: locked,
          alignments: [Alignment.centerLeft, Alignment.centerRight],
          padding: EdgeInsets.only(
            left: full
                ? math.max(MediaQuery.viewPaddingOf(context).left, 20)
                : 6,
            right: full
                ? math.max(MediaQuery.viewPaddingOf(context).right, 20)
                : 6,
          ),
          onUnlock: _unlock,
          onBlocked: () => _say(tr('已锁定，点击锁图标解锁')),
        ),
      ],
    );
  }

  Widget _controls(
    BuildContext context, {
    required bool full,
    required bool visible,
  }) {
    final session = _session;
    final preferences = session.store.playbackPreferences;
    final padding = MediaQuery.viewPaddingOf(context);
    final inset = full ? 12.0 : 6.0;
    final left = full ? math.max(padding.left, inset) : inset;
    final right = full ? math.max(padding.right, inset) : inset;
    final top = full ? math.max(padding.top, inset) : 6.0;
    final bottom = full ? math.max(padding.bottom, inset) : 6.0;
    final playing = !session.paused;
    final danmaku = session.danmakuEnabled;
    final fullscreen = PlayerAction(
      icon: _fullscreen
          ? Icons.fullscreen_exit_rounded
          : Icons.fullscreen_rounded,
      label: _fullscreen ? tr('退出全屏') : tr('全屏'),
      glass: false,
      onPressed: _toggleFullscreen,
    );
    final danmakuControl = PlayerAction(
      icon: danmaku ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
      label: danmaku ? tr('关闭弹幕') : tr('打开弹幕'),
      selected: danmaku,
      glass: false,
      haptic: CineHaptic.selection,
      onPressed: () => _change(session.toggleDanmaku),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top + 96,
          child: const PlayerShade(top: true),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: bottom + 144,
          child: const PlayerShade(),
        ),
        if (full && isTouchPlatform(context))
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: left),
              child: PlayerLockButton(
                locked: false,
                onPressed: _lock,
                glass: false,
              ),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: top,
          child: Row(
            children: [
              PlayerAction(
                icon: Icons.arrow_back_rounded,
                label: _fullscreen ? tr('退出全屏') : tr('返回'),
                glass: false,
                onPressed: () => unawaited(Navigator.maybePop(context)),
              ),
              if (PlayerHomeButton.available(context))
                const PlayerHomeButton(glass: false),
              Expanded(
                flex: 3,
                child: PlayerTitle(
                  title: session.detail.drama.title,
                  episode: session.episode.label,
                ),
              ),
              if (full)
                Flexible(
                  flex: 2,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          if (preferences.showNetworkSpeed)
                            NetworkSpeedText(
                              session: session,
                              active: visible,
                              style: playerStatusStyle.copyWith(
                                shadows: playerOverlayShadows,
                              ),
                            ),
                          _FullSystemStatus(
                            active: visible,
                            showClock: preferences.showClock,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (full)
                PlayerFollowAction(
                  store: widget.store,
                  drama: session.detail.drama,
                  glass: false,
                ),
              if (widget.onMiniWindow != null)
                PlayerAction(
                  icon: Icons.picture_in_picture_alt_rounded,
                  label: tr('小窗'),
                  glass: false,
                  onPressed: _miniWindow,
                ),
              if (!full && session.error != null) fullscreen,
              PlayerRouteAction(onPressed: _openRoutes),
              PlayerAction(
                icon: Icons.settings_rounded,
                label: tr('播放设置'),
                glass: false,
                onPressed: full
                    ? () => _openPanel(_Panel.settings)
                    : _openSettings,
              ),
            ],
          ),
        ),
        if (full || session.error == null)
          Positioned(
            left: left,
            right: right,
            bottom: bottom,
            child: PlayerTransportDock(
              progress: _progress(context, active: visible),
              pinned: fullscreen,
              leading: [
                if (full)
                  PlayerAction(
                    icon: Icons.skip_previous_rounded,
                    label: tr('上一集'),
                    glass: false,
                    onPressed: session.hasPrevious
                        ? () => unawaited(session.previous())
                        : null,
                  ),
                PlayerAction(
                  icon: playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  label: playing ? tr('暂停') : tr('播放'),
                  iconSize: 28,
                  emphasized: session.ready,
                  glass: false,
                  onPressed: session.ready ? session.togglePlayback : null,
                ),
                if (full)
                  PlayerAction(
                    icon: Icons.skip_next_rounded,
                    label: tr('下一集'),
                    glass: false,
                    onPressed: session.hasNext
                        ? () => unawaited(session.next())
                        : null,
                  ),
              ],
              trailing: [
                if (session.danmakuSupported) danmakuControl,
                if (full) ...[
                  PlayerAction(
                    icon: Icons.playlist_play_rounded,
                    label: tr('选集'),
                    glass: false,
                    onPressed: () => _openPanel(_Panel.episodes),
                  ),
                  PlayerAction(
                    label: tr('清晰度'),
                    text: session.qualityLabel,
                    glass: false,
                    onPressed: session.ready && !session.local
                        ? () => _openPanel(_Panel.quality)
                        : null,
                  ),
                  PlayerAction(
                    label: tr('倍速'),
                    text: '${session.speed}x',
                    glass: false,
                    onPressed: session.ready
                        ? () => _openPanel(_Panel.speed)
                        : null,
                  ),
                  PlayerAction(
                    icon: Icons.aspect_ratio_rounded,
                    label: tr('画面比例 · {0}', [session.videoFit.label]),
                    selected: session.videoFit != VideoFit.auto,
                    glass: false,
                    onPressed: () => _openPanel(_Panel.fit),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _panelContent(_Panel panel) {
    final session = _session;
    final title = switch (panel) {
      _Panel.episodes => tr('选集'),
      _Panel.settings => tr('播放设置'),
      _Panel.speed => tr('倍速'),
      _Panel.quality => tr('清晰度'),
      _Panel.fit => tr('画面比例'),
    };
    void choose(Future<void> Function() change) {
      _closePanel();
      unawaited(_change(change));
    }

    return Column(
      key: ValueKey(panel),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlayerHeader(
          title: title,
          subtitle: panel == _Panel.episodes
              ? tr('共 {0} 集', [session.detail.episodes.length])
              : null,
          onClose: _closePanel,
        ),
        Expanded(
          child: switch (panel) {
            _Panel.episodes => EpisodeGrid(
              episodes: session.detail.episodes,
              current: session.index,
              selecting: false,
              selected: const {},
              touch: isTouchPlatform(context),
              cineGlass: true,
              onSelectionChanged: () {},
              onPick: (index) {
                _closePanel();
                if (index != session.index) unawaited(session.play(index));
              },
            ),
            _Panel.settings => PlaybackSettingsList(
              session: session,
              onFailure: _saveFailed,
              onRoutes: () {
                _closePanel();
                unawaited(_openRoutes());
              },
              onCast: () {
                _closePanel();
                unawaited(_cast());
              },
              onMiniWindow: widget.onMiniWindow == null
                  ? null
                  : () {
                      _closePanel();
                      _miniWindow();
                    },
            ),
            _Panel.speed => PlayerChoices<double>(
              values: playbackSpeeds.reversed.toList(),
              selected: session.speed,
              label: (value) => '${value}x',
              onSelected: (value) => choose(() => session.setSpeed(value)),
            ),
            _Panel.quality => PlayerChoices<int>(
              values: [...session.qualities, 0],
              selected: session.quality,
              label: (value) => value == 0 ? tr('自动') : '${value}P',
              onSelected: (value) => choose(() => session.setQuality(value)),
            ),
            _Panel.fit => PlayerChoices<VideoFit>(
              values: VideoFit.values,
              selected: session.videoFit,
              label: (value) => value.label,
              onSelected: (value) => choose(() => session.setVideoFit(value)),
            ),
          },
        ),
      ],
    );
  }

  Widget _progress(BuildContext context, {required bool active}) =>
      RepaintBoundary(
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: active,
          builder: _progressBar,
        ),
      );

  Widget _progressBar(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final generation = session.videoGeneration;
    final slider = Slider(
      key: ValueKey(generation),
      value: position,
      max: max,
      secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
        0.0,
        max,
      ),
      semanticFormatterCallback: (value) =>
          formatClock(Duration(milliseconds: value.round())),
      onChangeStart: seekable
          ? (value) {
              _seekTimer?.cancel();
              _seekTarget = null;
              _hideTimer?.cancel();
              unawaited(
                HapticFeedback.selectionClick().catchError((Object _) {}),
              );
              setState(() {
                _dragging = true;
                _seekValue = value;
              });
            }
          : null,
      onChanged: seekable
          ? (value) => setState(() => _seekValue = value)
          : null,
      onChangeEnd: (value) {
        if (generation != session.videoGeneration) return;
        _dragging = false;
        if (seekable) {
          _seekTarget = value;
          _seekTimer?.cancel();
          _seekTimer = Timer(const Duration(seconds: 2), () {
            if (mounted) setState(_endSeek);
          });
          unawaited(
            session.seekTo(Duration(milliseconds: value.round()), manual: true),
          );
          setState(() {});
        } else {
          setState(_endSeek);
        }
        _scheduleHide();
      },
    );
    final dragging = _dragging;
    return PlayerProgress(
      slider: slider,
      elapsed: formatClock(Duration(milliseconds: position.round())),
      total: formatClock(duration),
      dragging: dragging,
      availability: session.danmaku.densityCurve,
    );
  }

  Widget _thinProgress(BuildContext context) => PlaybackProgressBuilder(
    player: _session.player,
    listenBuffer: false,
    minInterval: const Duration(seconds: 1),
    builder: (context) {
      final state = _session.player.state;
      final duration = state.duration.inMilliseconds;
      return LinearProgressIndicator(
        value: duration > 0 ? state.position.inMilliseconds / duration : 0,
        minHeight: 2,
        color: Theme.of(context).colorScheme.primary,
        backgroundColor: Colors.white.withValues(alpha: .2),
      );
    },
  );

  Widget _seekBubble(double value) {
    final label = Text.rich(
      TextSpan(
        text: formatClock(Duration(milliseconds: value.round())),
        children: [
          TextSpan(
            text: ' / ${formatClock(_session.player.state.duration)}',
            style: TextStyle(color: Colors.white.withValues(alpha: .6)),
          ),
        ],
      ),
      style: AppDesign.of(context).pageTitle.copyWith(
        color: Colors.white,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final content = SeekPreview(
      session: _session,
      positionMs: value.round(),
      child: label,
    );
    return PlayerHud(child: content);
  }

  Widget _streakBadge() {
    final forward = _streak > 0;
    final state = _session.player.state;
    final target = (state.position.inMilliseconds + _streak * 10000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(
          forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
          size: CineIconSize.regular,
          color: Colors.white,
        ),
        Text(
          '${tr('{0} {1} 秒', [forward ? tr('快进') : tr('快退'), _streak.abs() * 10])} · ${formatClock(Duration(milliseconds: target))}',
          style: AppDesign.of(context).cardTitle.copyWith(
            color: Colors.white,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
    return IgnorePointer(
      child: Align(
        alignment: Alignment(forward ? .75 : -.75, 0),
        child: PlayerHud(child: content),
      ),
    );
  }

  void _changeTab(int index) {
    if (_selecting) _select(false);
    _tabs.animateTo(
      index,
      duration: Motion.of(context, Motion.long),
      curve: Motion.standard,
    );
  }

  Widget _details(BuildContext context) {
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: CineSegmentedControl<int>(
              segments: [
                CineSegment(
                  value: 0,
                  label: tr('简介'),
                  icon: Icons.notes_rounded,
                ),
                CineSegment(
                  value: 1,
                  label: tr('选集'),
                  icon: Icons.playlist_play_rounded,
                ),
              ],
              value: _tabs.index,
              onChanged: _changeTab,
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              physics: _selecting ? const NeverScrollableScrollPhysics() : null,
              children: [_intro(context), _episodes(context)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _intro(BuildContext context) {
    final session = _session;
    final drama = session.detail.drama;
    final meta = [
      SourceSite.byId(drama.source).name,
      tr('共 {0} 集', [session.detail.episodes.length]),
      if (drama.releaseLabel != tr('状态未知')) drama.releaseLabel,
      if (drama.category.isNotEmpty) drama.category,
    ];
    final description = drama.description.trim();
    final design = AppDesign.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        CineGroupedCard(
          borderRadius: playerPanelRadius,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(drama.title, style: design.pageTitle),
                    ),
                  ),
                  FollowPill(store: widget.store, drama: drama),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [for (final item in meta) CineBadge(label: item)],
              ),
              Text(
                description.isEmpty ? tr('暂无简介') : description,
                style: design.body,
              ),
            ],
          ),
        ),
        if (session.detail.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: SeasonStrip(
              seasons: session.detail.seasons,
              current: drama.id,
              store: widget.store,
              metaSize: 13,
              tagSize: 12,
              sectionSize: 15,
              collapsed: false,
              currentStatus: tr('正在播放'),
              onSelected: (season) => unawaited(_playSeason(season)),
            ),
          ),
      ],
    );
  }

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }

  Widget _episodes(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final episodes = session.detail.episodes;
    final drama = session.detail.drama;
    final all = _selected.length == episodes.length;
    void toggleAll() => setState(() {
      all
          ? _selected.clear()
          : _selected.addAll(List.generate(episodes.length, (i) => i));
    });
    final status = drama.releaseLabel == tr('状态未知')
        ? ''
        : '${drama.releaseLabel} · ';
    final header = SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _selecting
                    ? tr('已选 {0} 集', [_selected.length])
                    : tr('{0}共 {1} 集', [status, episodes.length]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppDesign.of(
                  context,
                ).meta.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
            if (_canDownload && !_selecting)
              CineRoundAction(
                icon: Icons.download_rounded,
                label: tr('下载选集'),
                onPressed: () => _select(true),
              ),
          ],
        ),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: EpisodeGrid(
            header: header,
            episodes: episodes,
            current: session.index,
            selecting: _selecting,
            selected: _selected,
            touch: isTouchPlatform(context),
            cineGlass: true,
            onSelectionChanged: () => setState(() {}),
            onPick: (index) {
              if (index != session.index) unawaited(session.play(index));
            },
          ),
        ),
        if (_selecting)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: CineBatchBar(
              label: tr('已选择 {0} 集', [_selected.length]),
              actions: [
                CineFilterPill(
                  label: tr('取消'),
                  onPressed: () => _select(false),
                ),
                CineFilterPill(
                  label: all ? tr('取消全选') : tr('全选'),
                  selected: all,
                  onPressed: toggleAll,
                ),
                CineActionPill(
                  label: tr('开始下载'),
                  icon: Icons.download_rounded,
                  onPressed: _selected.isEmpty ? null : _download,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

class _FullSystemStatus extends StatefulWidget {
  const _FullSystemStatus({required this.active, required this.showClock});
  final bool active;
  final bool showClock;

  @override
  State<_FullSystemStatus> createState() => _FullSystemStatusState();
}

class _FullSystemStatusState extends State<_FullSystemStatus> {
  static const _interval = Duration(seconds: 20);
  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  DateTime? _lastBatteryAt;
  bool _batteryLoading = false;
  ({int level, bool charging})? _battery;

  @override
  void initState() {
    super.initState();
    _sync(fromLifecycle: true);
  }

  @override
  void didUpdateWidget(_FullSystemStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _sync(fromLifecycle: true);
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  void _sync({required bool fromLifecycle}) {
    if (!widget.active) {
      _clockTimer?.cancel();
      _clockTimer = null;
      return;
    }
    _tick(notify: !fromLifecycle);
    _clockTimer ??= Timer.periodic(_interval, (_) => _tick(notify: true));
  }

  void _tick({required bool notify}) {
    final now = DateTime.now();
    if (now.hour != _now.hour || now.minute != _now.minute) {
      if (notify && mounted) {
        setState(() => _now = now);
      } else {
        _now = now;
      }
    }
    if (!_batteryLoading &&
        (_lastBatteryAt == null ||
            now.difference(_lastBatteryAt!) >= _interval)) {
      _lastBatteryAt = now;
      _batteryLoading = true;
      unawaited(_pollBattery());
    }
  }

  Future<void> _pollBattery() async {
    try {
      final battery = await AppDevice.battery();
      if (!mounted) return;
      if (battery != _battery) {
        if (widget.active) {
          setState(() => _battery = battery);
        } else {
          _battery = battery;
        }
      }
    } finally {
      _batteryLoading = false;
    }
  }

  Widget _batteryMark(({int level, bool charging}) battery) {
    const levels = [
      Icons.battery_0_bar_rounded,
      Icons.battery_1_bar_rounded,
      Icons.battery_2_bar_rounded,
      Icons.battery_3_bar_rounded,
      Icons.battery_4_bar_rounded,
      Icons.battery_5_bar_rounded,
      Icons.battery_6_bar_rounded,
      Icons.battery_full_rounded,
    ];
    final level = battery.level.clamp(0, 100);
    return Semantics(
      label: tr('电量 {0}%', [level]),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          Icon(
            battery.charging
                ? Icons.battery_charging_full_rounded
                : levels[(level * 7 / 100).round()],
            size: CineIconSize.md,
            color: Colors.white,
          ),
          Text(
            '$level%',
            style: AppDesign.of(
              context,
            ).meta.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final battery = _battery;
    if (battery == null && !widget.showClock) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (battery != null) ...[
          _batteryMark(battery),
          const SizedBox(width: 12),
        ],
        if (widget.showClock)
          Text(
            '${_two(_now.hour)}:${_two(_now.minute)}',
            style: AppDesign.of(
              context,
            ).meta.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
          ),
      ],
    );
  }
}
