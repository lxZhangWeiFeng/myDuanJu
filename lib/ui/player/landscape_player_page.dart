import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../components/cine_cards.dart';
import '../components/cine_pressable.dart';
import '../android/pages/android_season_strip.dart';
import '../android/player/android_player_chrome.dart';
import '../android/player/android_player_progress.dart';
import '../app_scope.dart';
import '../detail/season_strip.dart';
import '../downloads/download_actions.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_availability.dart';
import 'danmaku_overlay.dart';
import '../widgets/follow_button.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_home_button.dart';
import 'player_save_warning.dart';
import 'player_lock.dart';
import 'player_status.dart';
import 'fade_presence.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'swipe_controls.dart';
import 'seek_preview.dart';
import 'subtitle_overlay.dart';
import 'window_fullscreen.dart';
import 'player_input.dart';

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
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _lockOverlayKey = GlobalKey<PlayerLockOverlayState>();
  late final _tabs = TabController(length: 2, initialIndex: 1, vsync: this);
  final _selected = <int>{};
  final _links = {
    _Panel.speed: LayerLink(),
    _Panel.quality: LayerLink(),
    _Panel.fit: LayerLink(),
  };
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
  bool _visible = true;
  bool _selecting = false;
  bool _holding = false;
  bool _dragging = false;
  bool _casting = false;
  double? _seekValue;
  double? _seekTarget;
  int _streak = 0;
  _Panel? _panel;
  int _sidePanelMount = 0;
  bool _sidePanelShown = false;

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

  void _fullscreen(bool full) {
    _cancelTap();
    final onFullscreen = widget.onFullscreen;
    if (onFullscreen != null) {
      onFullscreen();
    } else {
      _rotate(full);
    }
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
    if (widget.onFullscreen == null && widget.followSensor) {
      unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.auto));
    }
    _session.addListener(_bind);
    _tabs.addListener(_tabChanged);
    _bind();
    _scheduleHide();
  }

  void _tabChanged() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (full == _full) return;
    _cancelTap();
    _full = full;
    _panel = null;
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
    if (widget.onFullscreen == null) {
      if (_full == true && desktopPlatform) {
        unawaited(setWindowFullScreen(false));
      }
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
    _tapTimer?.cancel();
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

  void _rotate(bool full) {
    _cancelTap();
    unawaited(
      desktopPlatform
          ? setWindowFullScreen(!full)
          : AppDevice.setPlayerOrientation(
              full ? PlayerOrientation.portrait : PlayerOrientation.landscape,
            ),
    );
  }

  void _back(bool full) {
    if (_session.locked) {
      _lockOverlayKey.currentState?.reveal();
      _say(tr('已锁定，点击锁图标解锁'));
      return;
    }
    if (_panel != null) {
      setState(() => _panel = null);
      _scheduleHide();
    } else if (full) {
      _rotate(true);
    } else if (_selecting) {
      _select(false);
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

  void _select(bool selecting) => setState(() {
    _selecting = selecting;
    _selected.clear();
  });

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
      dark: false,
    ).whenComplete(() {
      if (mounted) _scheduleHide();
    });
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  void _download() {
    final detail = _session.detail;
    final episodes = [
      for (final index in _selected.toList()..sort()) detail.episodes[index],
    ];
    _select(false);
    unawaited(downloadEpisodes(context, widget.store, detail, episodes));
  }

  @override
  Widget build(BuildContext context) {
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    final theme = Theme.of(context);
    final cine = isAndroidUi(context);
    final dark = playerTheme(context);
    final video = Theme(
      data: dark,
      child: Builder(builder: (context) => _video(context, full)),
    );
    return DesktopPlayerShortcuts(
      controller: _inputs,
      repeatSeek: false,
      child: PopScope(
        canPop: !full && !_selecting && _panel == null && !_session.locked,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back(full);
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: full
              ? AppTheme.systemBars(Brightness.dark)
              : AppTheme.systemBars(theme.brightness).copyWith(
                  statusBarIconBrightness: Brightness.light,
                  statusBarBrightness: Brightness.dark,
                ),
          child: full
              ? Scaffold(backgroundColor: Colors.black, body: video)
              : Scaffold(
                  backgroundColor: theme.colorScheme.surface,
                  body: Column(
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: SizedBox(
                          width: double.infinity,
                          height: MediaQuery.paddingOf(context).top,
                        ),
                      ),
                      if (cine)
                        SafeArea(
                          top: false,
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
                        )
                      else
                        AspectRatio(aspectRatio: 16 / 9, child: video),
                      Expanded(child: _details(context)),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _video(BuildContext context, bool full) {
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: _panel == null,
      child: _videoBody(context, full),
    );
  }

  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.video,
    onHint: _say,
    onFullscreen: () => _fullscreen(
      MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height,
    ),
  );

  Widget _videoBody(BuildContext context, bool full) {
    final session = _session;
    final locked = session.locked;
    final visible = !locked && (_visible || _pinned);
    final cine = isAndroidUi(context);
    final sidePanel = switch (_panel) {
      final panel? when !cine && full && _sidePanel(panel) => _panelBody(
        context,
        panel,
      ),
      _ => null,
    };
    if (sidePanel != null && !_sidePanelShown) _sidePanelMount++;
    _sidePanelShown = sidePanel != null;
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
          cineGlass: cine,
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
              ? cine
                    ? AndroidPlayerLoading(session: session, buffering: true)
                    : const IgnorePointer(
                        child: Center(child: CircularProgressIndicator()),
                      )
              : null,
        ),
        FadePresence(
          duration: Motion.short,
          child: session.loading || session.awaitingFirstFrame
              ? cine
                    ? AndroidPlayerLoading(session: session)
                    : PlaybackLoading(session: session)
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? =>
              cine
                  ? Padding(
                      padding: EdgeInsets.only(top: 56, bottom: full ? 108 : 0),
                      child: AndroidPlayerFailure(
                        session: session,
                        error: error,
                      ),
                    )
                  : PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        FadePresence(
          scaleFrom: .9,
          child: _streak != 0 ? _streakBadge(full) : null,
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
                child: cine
                    ? ExcludeFocus(
                        excluding: !visible || _panel != null,
                        child: ExcludeSemantics(
                          excluding: !visible || _panel != null,
                          child: _androidControls(
                            context,
                            full: full,
                            visible: visible,
                          ),
                        ),
                      )
                    : full
                    ? _fullControls(context, visible)
                    : _miniControls(context, visible),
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
                    child: _holding || !session.boostLocked
                        ? IgnorePointer(child: _boostBadge(locked: false))
                        : _boostBadge(locked: true),
                  )
                : null,
          ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            left: 12,
            right: 12,
            bottom: full ? 120 : 64,
            child: cine
                ? AndroidPlayerSaveWarning(
                    message: warning,
                    retry: session.saveProgress,
                  )
                : _saveWarning(warning),
          ),
        if (cine && full)
          AndroidPlayerDrawer(
            onClose: _closePanel,
            child: _panel == null ? null : _androidPanel(_panel!),
          ),
        if (!cine)
          Positioned.fill(
            child: FadePresence(
              child: switch (_panel) {
                final panel? when full => GestureDetector(
                  onTap: _closePanel,
                  child: ColoredBox(
                    color: _sidePanel(panel)
                        ? const Color(0x4D000000)
                        : Colors.transparent,
                  ),
                ),
                _ => null,
              },
            ),
          ),
        if (!cine)
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            width: 360,
            child: FadePresence(
              // A fresh key on every show keeps reopen-during-fade from reusing
              // the closing panel's state, matching the old unmount behavior.
              key: ValueKey(_sidePanelMount),
              duration: Motion.long,
              slideFrom: const Offset(1, 0),
              child: sidePanel,
            ),
          ),
        if (_panel case final panel? when full && !cine)
          if (!_sidePanel(panel))
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _links[panel]!,
                showWhenUnlinked: false,
                targetAnchor: Alignment.topCenter,
                followerAnchor: Alignment.bottomCenter,
                offset: const Offset(0, -6),
                child: _popup(context, panel),
              ),
            ),
        FadePresence(
          duration: Motion.medium,
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: cine
                        ? AndroidPlayerHud(child: Text(_hint))
                        : Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .72),
                              borderRadius: BorderRadius.circular(
                                CineRadius.radiusControl,
                              ),
                            ),
                            child: Text(
                              _hint,
                              style: AppDesign.of(
                                context,
                              ).body.copyWith(color: Colors.white),
                            ),
                          ),
                  ),
                ),
        ),
        if (!locked) PlaybackNoticeCapsule(session: _session),
        PlayerLockOverlay(
          key: _lockOverlayKey,
          locked: locked,
          cineGlass: cine,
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

  bool _sidePanel(_Panel panel) =>
      panel == _Panel.episodes || panel == _Panel.settings;

  Widget _androidControls(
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
    final fullscreen = AndroidPlayerAction(
      icon: full ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      label: full ? tr('退出全屏') : tr('全屏'),
      glass: false,
      onPressed: full ? () => _rotate(true) : () => _fullscreen(false),
    );
    final danmakuControl = AndroidPlayerAction(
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
          child: const AndroidPlayerShade(top: true),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: bottom + 144,
          child: const AndroidPlayerShade(),
        ),
        if (full)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: left),
              child: PlayerLockButton(
                locked: false,
                onPressed: _lock,
                cineGlass: true,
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
              AndroidPlayerAction(
                icon: Icons.arrow_back_rounded,
                label: full ? tr('退出全屏') : tr('返回'),
                glass: false,
                onPressed: full
                    ? () => _rotate(true)
                    : () => unawaited(Navigator.maybePop(context)),
              ),
              if (PlayerHomeButton.available(context))
                const PlayerHomeButton(glass: false),
              Expanded(
                flex: 3,
                child: AndroidPlayerTitle(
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
                AndroidPlayerFollowAction(
                  store: widget.store,
                  drama: session.detail.drama,
                  glass: false,
                ),
              if (widget.onMiniWindow != null)
                AndroidPlayerAction(
                  icon: Icons.picture_in_picture_alt_rounded,
                  label: tr('小窗'),
                  glass: false,
                  onPressed: _miniWindow,
                ),
              if (!full && session.error != null) fullscreen,
              AndroidPlayerRouteAction(onPressed: _openRoutes),
              AndroidPlayerAction(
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
            child: AndroidPlayerTransportDock(
              progress: _progress(context, active: visible),
              pinned: fullscreen,
              leading: [
                if (full)
                  AndroidPlayerAction(
                    icon: Icons.skip_previous_rounded,
                    label: tr('上一集'),
                    glass: false,
                    onPressed: session.hasPrevious
                        ? () => unawaited(session.previous())
                        : null,
                  ),
                AndroidPlayerAction(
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
                  AndroidPlayerAction(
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
                  AndroidPlayerAction(
                    icon: Icons.playlist_play_rounded,
                    label: tr('选集'),
                    glass: false,
                    onPressed: () => _openPanel(_Panel.episodes),
                  ),
                  AndroidPlayerAction(
                    label: tr('清晰度'),
                    text: session.qualityLabel,
                    glass: false,
                    onPressed: session.ready && !session.local
                        ? () => _openPanel(_Panel.quality)
                        : null,
                  ),
                  AndroidPlayerAction(
                    label: tr('倍速'),
                    text: '${session.speed}x',
                    glass: false,
                    onPressed: session.ready
                        ? () => _openPanel(_Panel.speed)
                        : null,
                  ),
                  AndroidPlayerAction(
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

  Widget _androidPanel(_Panel panel) {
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
        AndroidPlayerHeader(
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
              touch: true,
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
            _Panel.speed => AndroidPlayerChoices<double>(
              values: playbackSpeeds.reversed.toList(),
              selected: session.speed,
              label: (value) => '${value}x',
              onSelected: (value) => choose(() => session.setSpeed(value)),
            ),
            _Panel.quality => AndroidPlayerChoices<int>(
              values: [...session.qualities, 0],
              selected: session.quality,
              label: (value) => value == 0 ? tr('自动') : '${value}P',
              onSelected: (value) => choose(() => session.setQuality(value)),
            ),
            _Panel.fit => AndroidPlayerChoices<VideoFit>(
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

  Widget _miniControls(BuildContext context, bool visible) {
    final session = _session;
    final padding = MediaQuery.paddingOf(context);
    final left = padding.left + 4;
    final right = padding.right + 4;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 64, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 96, top: false),
          ),
        ),
        Positioned(
          left: left,
          right: right,
          top: 0,
          height: 48,
          child: Row(
            children: [
              _icon(
                Icons.arrow_back_rounded,
                tr('返回'),
                () => unawaited(Navigator.maybePop(context)),
              ),
              if (PlayerHomeButton.available(context))
                const PlayerHomeButton(size: 44),
              const Spacer(),
              if (widget.onMiniWindow != null)
                _icon(
                  Icons.picture_in_picture_alt_rounded,
                  tr('小窗'),
                  _miniWindow,
                ),
              _icon(Icons.swap_horiz_rounded, tr('线路与换源'), _openRoutes),
              _icon(Icons.settings_rounded, tr('播放设置'), _openSettings),
            ],
          ),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: 2,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: SizedBox(
                  height: 32,
                  child: _progress(context, thumb: 6, active: visible),
                ),
              ),
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    _playButton(size: 40, iconSize: 26),
                    const SizedBox(width: 4),
                    _clock(13, active: visible),
                    const Spacer(),
                    if (session.danmakuSupported) _danmakuButton(context),
                    _icon(
                      Icons.fullscreen_rounded,
                      tr('全屏'),
                      () => _fullscreen(false),
                      size: 40,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fullControls(BuildContext context, bool visible) {
    final session = _session;
    final preferences = session.store.playbackPreferences;
    final padding = MediaQuery.viewPaddingOf(context);
    final left = math.max(padding.left, 20.0);
    final right = math.max(padding.right, 20.0);
    final top = math.max(padding.top, 8.0);
    final bottom = math.max(padding.bottom, 8.0);
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    final ready = session.ready;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 110, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 150, top: false),
          ),
        ),
        if (!desktopPlatform)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: left),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: top,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 700 ||
                    MediaQuery.textScalerOf(context).scale(16) > 22;
                return Row(
                  children: [
                    _icon(
                      Icons.arrow_back_rounded,
                      tr('退出全屏'),
                      () => _rotate(true),
                    ),
                    if (!compact && PlayerHomeButton.available(context))
                      const PlayerHomeButton(size: 44),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.detail.drama.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppDesign.of(context).sectionTitle.copyWith(
                              color: Colors.white,
                              shadows: shadow,
                            ),
                          ),
                          Text(
                            session.episode.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppDesign.of(context).meta.copyWith(
                              color: Colors.white.withValues(alpha: .78),
                              shadows: shadow,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FollowIcon(
                      store: widget.store,
                      drama: session.detail.drama,
                      color: Colors.white,
                      activeColor: Theme.of(
                        context,
                      ).colorScheme.primaryFixedDim,
                      size: 22,
                      extent: 44,
                    ),
                    const SizedBox(width: 8),
                    if (!compact && preferences.showNetworkSpeed) ...[
                      NetworkSpeedText(
                        session: session,
                        active: visible,
                        style: AppDesign.of(context).meta.copyWith(
                          color: Colors.white.withValues(alpha: .78),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    if (!compact)
                      _FullSystemStatus(
                        active: visible,
                        showClock: preferences.showClock,
                      ),
                    const SizedBox(width: 4),
                    if (constraints.maxWidth >= 330 && session.danmakuSupported)
                      _danmakuButton(context),
                    if (!compact && widget.onMiniWindow != null)
                      _icon(
                        Icons.picture_in_picture_alt_rounded,
                        tr('小窗'),
                        _miniWindow,
                      ),
                    _icon(
                      Icons.settings_rounded,
                      tr('播放设置'),
                      () => _openPanel(_Panel.settings),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        Positioned(
          left: left + 8,
          right: right + 8,
          bottom:
              bottom +
              math.max(50, MediaQuery.textScalerOf(context).scale(14) + 27),
          height: 36,
          child: _progress(context, thumb: 8, active: visible),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          _playButton(size: 44, iconSize: 30),
                          const SizedBox(width: 4),
                          _clock(13, active: visible),
                          const SizedBox(width: 8),
                          _icon(
                            Icons.skip_previous_rounded,
                            tr('上一集'),
                            session.hasPrevious
                                ? () => unawaited(session.previous())
                                : null,
                            iconSize: 28,
                          ),
                          _icon(
                            Icons.skip_next_rounded,
                            tr('下一集'),
                            session.hasNext
                                ? () => unawaited(session.next())
                                : null,
                            iconSize: 28,
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          _icon(
                            Icons.playlist_play_rounded,
                            tr('选集'),
                            () => _openPanel(_Panel.episodes),
                            iconSize: 28,
                          ),
                          CompositedTransformTarget(
                            link: _links[_Panel.quality]!,
                            child: _textButton(
                              session.qualityLabel,
                              tr('清晰度'),
                              ready && !session.local
                                  ? () => _openPanel(_Panel.quality)
                                  : null,
                            ),
                          ),
                          CompositedTransformTarget(
                            link: _links[_Panel.speed]!,
                            child: _textButton(
                              '${session.speed}x',
                              tr('倍速'),
                              ready ? () => _openPanel(_Panel.speed) : null,
                              bold: true,
                            ),
                          ),
                          CompositedTransformTarget(
                            link: _links[_Panel.fit]!,
                            child: _icon(
                              Icons.aspect_ratio_rounded,
                              tr('画面比例 · {0}', [session.videoFit.label]),
                              () => _openPanel(_Panel.fit),
                              color: session.videoFit == VideoFit.auto
                                  ? null
                                  : Theme.of(context).colorScheme.primary,
                            ),
                          ),
                          _icon(
                            Icons.fullscreen_exit_rounded,
                            tr('退出全屏'),
                            () => _rotate(true),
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
      ],
    );
  }

  Widget _playButton({required double size, required double iconSize}) {
    final playing = !_session.paused;
    return _icon(
      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      playing ? tr('暂停') : tr('播放'),
      _session.ready ? _session.togglePlayback : null,
      size: size,
      iconSize: iconSize,
    );
  }

  Widget _clock(double fontSize, {required bool active}) =>
      PlaybackProgressBuilder(
        player: _session.player,
        active: active,
        listenBuffer: false,
        builder: (context) {
          final state = _session.player.state;
          final position = _seekValue != null
              ? Duration(milliseconds: _seekValue!.round())
              : state.position;
          return Text(
            '${formatClock(position)} / ${formatClock(state.duration)}',
            maxLines: 1,
            style: TextStyle(
              fontSize: fontSize,
              color: Colors.white.withValues(alpha: .86),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
        },
      );

  Widget _danmakuButton(BuildContext context) {
    final enabled = _session.danmakuEnabled;
    return _icon(
      enabled ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
      enabled ? tr('关闭弹幕') : tr('打开弹幕'),
      () => _change(_session.toggleDanmaku),
      color: enabled ? Theme.of(context).colorScheme.primary : null,
      size: 40,
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
  }) => IconButton(
    onPressed: onPressed,
    icon: ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon))),
    iconSize: iconSize,
    tooltip: label,
    color: color ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );

  Widget _textButton(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) => Semantics(
    label: label,
    button: true,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        textStyle: AppDesign.of(context).cardTitle.copyWith(
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      child: Text(text),
    ),
  );

  Widget _progress(
    BuildContext context, {
    double thumb = 6,
    required bool active,
  }) => RepaintBoundary(
    child: PlaybackProgressBuilder(
      player: _session.player,
      active: active,
      builder: (context) => _progressBar(context, thumb: thumb),
    ),
  );

  Widget _progressBar(BuildContext context, {required double thumb}) {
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
    if (isAndroidUi(context)) {
      return AndroidPlayerProgress(
        slider: slider,
        elapsed: formatClock(Duration(milliseconds: position.round())),
        total: formatClock(duration),
        dragging: dragging,
        availability: session.danmaku.densityCurve,
      );
    }
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: dragging ? 5 : 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: RoundSliderThumbShape(
          enabledThumbRadius: dragging ? thumb + 2 : thumb,
        ),
        overlayShape: SliderComponentShape.noOverlay,
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (session.danmaku.densityCurve.isNotEmpty)
            IgnorePointer(
              child: CustomPaint(
                painter: DanmakuAvailabilityPainter(
                  session.danmaku.densityCurve,
                ),
              ),
            ),
          ContainedSlider(slider: slider),
        ],
      ),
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
    return isAndroidUi(context)
        ? AndroidPlayerHud(child: content)
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .58),
              borderRadius: BorderRadius.circular(CineRadius.radiusControl),
            ),
            child: content,
          );
  }

  Widget _streakBadge(bool full) {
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
        child: isAndroidUi(context)
            ? AndroidPlayerHud(child: content)
            : Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(CineRadius.radiusPanel),
                ),
                child: content,
              ),
      ),
    );
  }

  Widget _boostBadge({required bool locked}) {
    final boost = _session.store.playbackPreferences.boostLabel;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(
          locked ? Icons.lock_rounded : Icons.fast_forward_rounded,
          size: CineIconSize.sm,
          color: Colors.white,
        ),
        Text(
          locked ? tr('{0} 已锁定 · 点击取消', [boost]) : tr('{0}播放中', [boost]),
          style: AppDesign.of(
            context,
          ).meta.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        if (locked)
          const Icon(Icons.close_rounded, size: 15, color: Colors.white70),
      ],
    );
    void unlockBoost() {
      unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
      _session.setBoostLocked(false);
      _say(tr('已恢复原倍速'));
    }

    if (isAndroidUi(context)) {
      return locked
          ? AndroidPlayerAction(
              icon: Icons.lock_rounded,
              label: tr('{0} 已锁定 · 点击取消', [boost]),
              text: tr('{0} 已锁定 · 点击取消', [boost]),
              haptic: CineHaptic.none,
              onPressed: unlockBoost,
            )
          : AndroidPlayerHud(child: content);
    }
    if (!locked) {
      return Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .52),
          borderRadius: BorderRadius.circular(CineRadius.radiusCard),
        ),
        child: content,
      );
    }
    return Material(
      color: Colors.black.withValues(alpha: .64),
      shape: StadiumBorder(
        side: BorderSide(color: Colors.white.withValues(alpha: .22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: unlockBoost,
        child: SizedBox(
          height: 34,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _saveWarning(String warning) =>
      PlayerSaveWarning(message: warning, retry: _session.saveProgress);

  Widget _panelBody(BuildContext context, _Panel panel) {
    final colors = Theme.of(context).colorScheme;
    final right = MediaQuery.viewPaddingOf(context).right;
    final session = _session;
    final episodes = panel == _Panel.episodes;
    return Material(
      color: colors.surfaceContainerLow.withValues(alpha: .94),
      child: Padding(
        padding: EdgeInsets.only(right: right, top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              children: [
                Text(
                  episodes ? tr('选集') : tr('播放设置'),
                  style: AppDesign.of(context).pageTitle,
                ),
                Expanded(
                  child: Text(
                    episodes
                        ? tr('共 {0} 集', [session.detail.episodes.length])
                        : '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppDesign.of(
                      context,
                    ).meta.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
                IconButton(
                  onPressed: _closePanel,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: tr('关闭'),
                ),
              ],
            ),
            Expanded(
              child: episodes
                  ? EpisodeGrid(
                      episodes: session.detail.episodes,
                      current: session.index,
                      selecting: false,
                      selected: const {},
                      touch: true,
                      onSelectionChanged: () {},
                      onPick: (index) {
                        _closePanel();
                        if (index != session.index) {
                          unawaited(session.play(index));
                        }
                      },
                    )
                  : PlaybackSettingsList(
                      session: session,
                      onFailure: _saveFailed,
                      onCast: () {
                        _closePanel();
                        unawaited(_cast());
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _popup(BuildContext context, _Panel panel) {
    final session = _session;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final maxHeight = math.max(
      120.0,
      MediaQuery.sizeOf(context).height -
          viewPadding.top -
          viewPadding.bottom -
          112,
    );
    return Material(
      color: AppDesign.of(context).playerPanelSurface,
      borderRadius: BorderRadius.circular(CineRadius.radiusControl),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(6),
          child: switch (panel) {
            _Panel.speed => _options<double>(
              values: playbackSpeeds.reversed.toList(),
              selected: session.speed,
              label: (value) => '${value}x',
              onSelected: (value) => _change(() => session.setSpeed(value)),
            ),
            _Panel.fit => _options<VideoFit>(
              values: VideoFit.values,
              selected: session.videoFit,
              label: (value) => value.label,
              onSelected: (value) => _change(() => session.setVideoFit(value)),
            ),
            _ => _options<int>(
              values: [...session.qualities, 0],
              selected: session.quality,
              label: (value) => value == 0 ? tr('自动') : '${value}P',
              onSelected: (value) => _change(() => session.setQuality(value)),
            ),
          },
        ),
      ),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in values)
            InkWell(
              borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
              onTap: () {
                _closePanel();
                onSelected(value);
              },
              child: Container(
                height: 36,
                constraints: const BoxConstraints(minWidth: 72),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                child: Text(
                  label(value),
                  style: AppDesign.of(context).cardTitle.copyWith(
                    fontWeight: value == selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: value == selected ? colors.primary : Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _details(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cine = isAndroidUi(context);
    return SafeArea(
      top: false,
      child: Column(
        children: [
          if (cine)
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
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: colors.outlineVariant),
                ),
              ),
              child: SizedBox(
                height: 48,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, label) in [
                          tr('简介'),
                          tr('选集'),
                        ].indexed)
                          Expanded(child: _tabButton(context, index, label)),
                      ],
                    ),
                    IgnorePointer(
                      child: AnimatedBuilder(
                        animation: _tabs.animation!,
                        builder: (context, child) => Align(
                          alignment: Alignment(
                            _tabs.animation!.value * 2 - 1,
                            1,
                          ),
                          child: child,
                        ),
                        child: FractionallySizedBox(
                          widthFactor: .5,
                          child: Center(
                            heightFactor: 1,
                            child: Container(
                              width: 32,
                              height: 3,
                              decoration: BoxDecoration(
                                color: colors.primary,
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(3),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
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

  Widget _tabButton(BuildContext context, int index, String label) {
    final colors = Theme.of(context).colorScheme;
    final selected = _tabs.index == index;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: () => _changeTab(index),
        child: Center(
          child: Text(
            label,
            style: AppDesign.of(context).cardTitle.copyWith(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
        ),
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

  Widget _intro(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final drama = session.detail.drama;
    final meta = [
      SourceSite.byId(drama.source).name,
      tr('共 {0} 集', [session.detail.episodes.length]),
      if (drama.releaseLabel != tr('状态未知')) drama.releaseLabel,
      if (drama.category.isNotEmpty) drama.category,
    ];
    final description = drama.description.trim();
    if (isAndroidUi(context)) {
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
                    AndroidPlayerFollowAction(
                      store: widget.store,
                      drama: drama,
                    ),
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
              child: AndroidSeasonStrip(
                seasons: session.detail.seasons,
                current: drama.id,
                store: widget.store,
                currentStatus: tr('正在播放'),
                onSelected: (season) => unawaited(_playSeason(season)),
              ),
            ),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  drama.title,
                  style: AppDesign.of(
                    context,
                  ).pageTitle.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
            ),
            Transform.translate(
              offset: const Offset(8, 0),
              child: FollowIcon(
                store: widget.store,
                drama: drama,
                color: colors.onSurfaceVariant,
                activeColor: colors.primary,
                extent: 44,
              ),
            ),
          ],
        ),
        Text(
          meta.join(' · '),
          style: AppDesign.of(
            context,
          ).meta.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Text(
          description.isEmpty ? tr('暂无简介') : description,
          style: AppDesign.of(context).body.copyWith(
            height: 1.6,
            color: description.isEmpty
                ? colors.onSurfaceVariant
                : colors.onSurface,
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
    final cine = isAndroidUi(context);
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
              if (cine)
                AndroidPlayerAction(
                  icon: Icons.download_rounded,
                  label: tr('下载选集'),
                  onPressed: () => _select(true),
                )
              else
                IconButton(
                  onPressed: () => _select(true),
                  icon: const Icon(Icons.download_rounded),
                  tooltip: tr('下载选集'),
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
            touch: true,
            cineGlass: cine,
            onSelectionChanged: () => setState(() {}),
            onPick: (index) {
              if (index != session.index) unawaited(session.play(index));
            },
          ),
        ),
        if (_selecting)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: cine
                ? AndroidPlayerBatchBar(
                    count: _selected.length,
                    all: all,
                    onCancel: () => _select(false),
                    onToggleAll: toggleAll,
                    onDownload: _selected.isEmpty ? null : _download,
                  )
                : Row(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => _select(false),
                        child: Text(tr('取消')),
                      ),
                      TextButton(
                        onPressed: toggleAll,
                        child: Text(all ? tr('取消全选') : tr('全选')),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: _selected.isEmpty ? null : _download,
                        icon: const Icon(
                          Icons.download_rounded,
                          size: CineIconSize.md,
                        ),
                        label: Text(tr('下载')),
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

class _Shade extends StatelessWidget {
  const _Shade({required this.height, required this.top});
  final double height;
  final bool top;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          stops: const [0, .45, 1],
          colors: const [
            Color(0xA6000000),
            Color(0x42000000),
            Color(0x00000000),
          ],
        ),
      ),
    ),
  );
}
