import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../media_controls.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../source_account.dart';
import '../app_scope.dart';
import '../components/cine_pressable.dart';
import '../settings/source_account_view.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_chrome.dart';
import 'player_lock.dart';
import 'player_progress.dart';
import 'player_status.dart';
import 'player_video.dart';
import 'seek_preview.dart';
import 'subtitle_overlay.dart';
import 'swipe_controls.dart';

String formatClock(Duration value) {
  final seconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}

enum _Popup { quality, speed, fit, sleep, volume }

class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.handle,
    required this.hint,
    this.touch = false,
    required this.fullscreen,
    required this.wide,
    required this.onFullscreen,
    required this.onWide,
    this.onWheel,
    this.onPointerDown,
    this.onMiniWindow,
    this.onEpisodes,
    required this.onSurface,
    required this.onSay,
  });
  final PlaybackHandle handle;
  final ValueListenable<String> hint;
  final bool touch;
  final bool fullscreen;
  final bool wide;
  final VoidCallback onFullscreen;
  final VoidCallback onWide;
  final bool Function(PointerSignalEvent)? onWheel;
  final bool Function(PointerDownEvent)? onPointerDown;
  final VoidCallback? onMiniWindow;
  final Future<void> Function()? onEpisodes;
  final VoidCallback onSurface;
  final ValueChanged<String> onSay;

  @override
  State<PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<PlayerSurface> {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _links = {for (final popup in _Popup.values) popup: LayerLink()};
  Timer? _hideTimer;
  Timer? _closeTimer;
  Timer? _tapTimer;
  int _tapSide = 0;
  Timer? _streakTimer;
  int? _primaryPointer;
  Offset? _primaryDown;
  int? _secondaryPointer;
  Offset? _secondaryDown;
  Offset? _lastDesktopTap;
  int _streak = 0;
  int _streakTaps = 0;
  bool _holding = false;
  bool _visible = true;
  bool _overBar = false;
  bool _accessibleNavigation = false;
  bool _sheetOpen = false;
  bool _casting = false;
  _Popup? _popup;
  double? _seekValue;
  final _hoverPosition = ValueNotifier<int?>(null);
  double? _seekTarget;
  Timer? _seekTimer;
  Player? _bound;
  int? _boundGeneration;

  PlaybackSession get _session => widget.handle.session;

  bool _canApplyTap(int generation) =>
      mounted &&
      generation == _session.videoGeneration &&
      !_session.exiting &&
      !_session.locked &&
      !_casting &&
      !_sheetOpen &&
      _popup == null;

  void _cancelTap() {
    _tapTimer?.cancel();
    _tapTimer = null;
    _tapSide = 0;
    _lastDesktopTap = null;
  }

  void _fullscreen() {
    _cancelTap();
    widget.onFullscreen();
  }

  void _miniWindow() {
    _cancelTap();
    widget.onMiniWindow?.call();
  }

  Future<void> _cast() async {
    if (!mounted || _casting || _session.exiting || _session.locked) return;
    _close();
    _casting = true;
    try {
      await startCast(context, _session);
    } finally {
      _casting = false;
    }
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  @override
  void initState() {
    super.initState();
    _session.addListener(_bind);
    _bind();
  }

  void _bind() {
    if (_boundGeneration != _session.videoGeneration) {
      _cancelTap();
      _boundGeneration = _session.videoGeneration;
      _streakTimer?.cancel();
      _streak = 0;
      _hoverPosition.value = null;
      _endSeek();
    }
    final player = _session.player;
    if (identical(player, _bound)) return;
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
          _refresh();
        }
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.volume]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _session.removeListener(_bind);
    _hoverPosition.dispose();
    _hideTimer?.cancel();
    _closeTimer?.cancel();
    _seekTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    if (_holding) _session.endBoost();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _refresh() {
    if (_session.exiting) return;
    if (mounted) setState(() {});
  }

  bool get _controlsVisible =>
      !_session.locked &&
      (_visible ||
          _session.paused ||
          _session.stalled ||
          !_session.ready ||
          _session.awaitingFirstFrame);

  bool get _lockable => widget.touch && widget.fullscreen && !desktopPlatform;

  void _lock() {
    _pressEnd();
    _cancelTap();
    _hideTimer?.cancel();
    if (_streak != 0) setState(_commitStreak);
    _close();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    widget.onSay(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    widget.onSay(tr('已解锁'));
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_accessibleNavigation) return;
    _hideTimer = Timer(Duration(milliseconds: widget.touch ? 3000 : 2500), () {
      final state = _session.player.state;
      if (!mounted ||
          _overBar ||
          _sheetOpen ||
          _popup != null ||
          _seekValue != null ||
          !state.playing ||
          state.buffering ||
          _session.boosting) {
        return;
      }
      setState(() => _visible = false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessibleNavigation = MediaQuery.accessibleNavigationOf(context);
    if (_accessibleNavigation) _visible = true;
    _scheduleHide();
  }

  void _show() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _open(_Popup popup) {
    _cancelTap();
    _closeTimer?.cancel();
    if (_popup != popup) setState(() => _popup = popup);
    _show();
  }

  void _closeLater() {
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 200), _close);
  }

  void _close() {
    _cancelTap();
    _closeTimer?.cancel();
    if (!mounted || _popup == null) return;
    setState(() => _popup = null);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_session.paused && _session.ready && !_session.stalled) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _tapUp(TapUpDetails details, double width) {
    if (!_canApplyTap(_session.videoGeneration)) return;
    widget.onSurface();
    final preferences = _session.store.playbackPreferences;
    final tapToPause =
        widget.touch && !desktopPlatform && preferences.tapToPause;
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

  void _wheel(PointerSignalEvent event) {
    if (_overBar || _popup != null) return;
    widget.onWheel?.call(event);
  }

  void _pointerDown(PointerDownEvent event) {
    if (_overBar || _popup != null) return;
    widget.onPointerDown?.call(event);
  }

  void _desktopPointerDown(PointerDownEvent event) {
    _pointerDown(event);
    if (event.buttons == kPrimaryMouseButton) {
      _primaryPointer = event.pointer;
      _primaryDown = event.position;
    } else if (event.buttons == kSecondaryMouseButton) {
      _secondaryPointer = event.pointer;
      _secondaryDown = event.position;
    }
  }

  void _desktopPointerMove(PointerMoveEvent event) {
    if (event.pointer == _primaryPointer &&
        _primaryDown != null &&
        (event.position - _primaryDown!).distance > kTouchSlop) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer &&
        _secondaryDown != null &&
        (event.position - _secondaryDown!).distance > kTouchSlop) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _desktopPointerUp(PointerUpEvent event) {
    if (event.pointer == _primaryPointer) {
      final down = _primaryDown;
      _primaryPointer = null;
      _primaryDown = null;
      if (down == null || (event.position - down).distance > kTouchSlop) {
        return;
      }
      if ((_tapTimer?.isActive ?? false) &&
          _lastDesktopTap != null &&
          (event.position - _lastDesktopTap!).distance <= kDoubleTapSlop) {
        _tapTimer!.cancel();
        _lastDesktopTap = null;
        _fullscreen();
        return;
      }
      _lastDesktopTap = event.position;
      _tapTimer?.cancel();
      final generation = _session.videoGeneration;
      _tapTimer = Timer(kDoubleTapTimeout, () {
        _lastDesktopTap = null;
        if (!_canApplyTap(generation)) return;
        widget.onSurface();
        _session.togglePlayback();
      });
      return;
    }
    if (event.pointer == _secondaryPointer) {
      final down = _secondaryDown;
      _secondaryPointer = null;
      _secondaryDown = null;
      if (down == null ||
          widget.fullscreen ||
          (event.position - down).distance > kTouchSlop) {
        return;
      }
      widget.onWide();
    }
  }

  void _desktopPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _primaryPointer) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _startStreak(int side) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    _streakTaps = 0;
    unawaited(HapticFeedback.selectionClick());
    _armStreak();
  }

  void _streakTap(int side) {
    _streakTaps++;
    if (_streakTaps.isEven) {
      _streak += side;
      unawaited(HapticFeedback.selectionClick());
    }
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 700), () {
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
    if (!_session.ready) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    _holding = true;
  }

  void _pressEnd() {
    if (!_holding) return;
    _holding = false;
    _session.endBoost();
  }

  Future<void> _change(Future<void> Function() change) async {
    _close();
    widget.onSurface();
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final state = _session.player.state;
      final locked = _session.locked;
      final visible = _controlsVisible;
      final popup = visible ? _popup : null;
      return MouseRegion(
        onHover: (_) => _show(),
        cursor: visible ? MouseCursor.defer : SystemMouseCursors.none,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: PlayerVideo(
                key: ValueKey(_session.player),
                handle: widget.handle,
                player: _session.player,
                fit: _session.videoFit,
              ),
            ),
            DanmakuOverlay(
              controller: _session.danmaku,
              video: _session.videoSize,
              fit: _session.videoFit,
              style: _session.danmakuStyle,
            ),
            if (widget.touch)
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _wheel,
                onPointerDown: _pointerDown,
                child: SwipeControls(
                  session: _session,
                  enabled: widget.fullscreen && !locked,
                  levels: _session.store.playbackPreferences.swipeLevels,
                  episodes: _session.store.playbackPreferences.swipeEpisodes,
                  child: LayoutBuilder(
                    builder: (context, constraints) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: locked
                          ? null
                          : (details) => _tapUp(details, constraints.maxWidth),
                      onLongPressStart: locked ? null : (_) => _pressStart(),
                      onLongPressEnd: locked ? null : (_) => _pressEnd(),
                      onLongPressCancel: locked ? null : _pressEnd,
                    ),
                  ),
                ),
              )
            else
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _wheel,
                onPointerDown: _desktopPointerDown,
                onPointerMove: _desktopPointerMove,
                onPointerUp: _desktopPointerUp,
                onPointerCancel: _desktopPointerCancel,
              ),
            FadePresence(
              duration: Motion.medium,
              child:
                  _session.ready &&
                      !_session.awaitingFirstFrame &&
                      _session.stalled
                  ? PlayerLoading(session: _session, buffering: true)
                  : null,
            ),
            FadePresence(
              duration: Motion.short,
              child: _session.loading || _session.awaitingFirstFrame
                  ? PlayerLoading(session: _session)
                  : null,
            ),
            FadePresence(
              duration: Motion.medium,
              child: switch (_session.error) {
                final error? => PlayerFailure(
                  session: _session,
                  error: error,
                  padding: const EdgeInsets.only(bottom: 112),
                ),
                null => null,
              },
            ),
            _pausedMark(
              _session.ready && !_session.awaitingFirstFrame && _session.paused,
            ),
            FadePresence(
              scaleFrom: .9,
              child: _streak != 0 ? _streakBadge() : null,
            ),
            RepaintBoundary(
              child: IgnorePointer(
                ignoring: !visible,
                child: ExcludeFocus(
                  excluding: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: state.playing
                        ? Motion.of(context, Motion.medium)
                        : Duration.zero,
                    child: Listener(
                      onPointerDown: widget.touch
                          ? (_) => _scheduleHide()
                          : null,
                      child: _controls(context, visible),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 108,
              child: MouseRegion(
                opaque: false,
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _overBar = true,
                onExit: (_) {
                  _overBar = false;
                  _scheduleHide();
                },
              ),
            ),
            if (popup != null)
              Positioned(
                left: 0,
                top: 0,
                child: CompositedTransformFollower(
                  link: _links[popup]!,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.topCenter,
                  followerAnchor: Alignment.bottomCenter,
                  offset: const Offset(0, -6),
                  child: MouseRegion(
                    onEnter: (_) => _closeTimer?.cancel(),
                    onExit: (_) => _closeLater(),
                    child: _PopupEnter(
                      key: ValueKey(popup),
                      child: _popupBody(context, popup),
                    ),
                  ),
                ),
              ),
            _hint(),
            if (visible && !locked)
              ValueListenableBuilder<int?>(
                valueListenable: _hoverPosition,
                builder: (context, hover, _) {
                  final position = _seekTarget == null
                      ? _seekValue?.round() ?? hover
                      : null;
                  if (position == null || !_session.ready) {
                    return const SizedBox.shrink();
                  }
                  return IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, -.32),
                      child: PlayerHud(
                        child: SeekPreview(
                          session: _session,
                          positionMs: position,
                          child: Text(
                            formatClock(Duration(milliseconds: position)),
                            style: AppDesign.of(context).sectionTitle.copyWith(
                              color: Colors.white,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (!locked) PlaybackNoticeCapsule(session: _session),
            if (_session.saveWarning case final warning?) _saveWarning(warning),
            PlayerLockOverlay(
              locked: locked,
              alignments: [Alignment.centerLeft, Alignment.centerRight],
              padding: const EdgeInsets.only(left: 20, right: 20),
              onUnlock: _unlock,
              onBlocked: () => widget.onSay(tr('已锁定，点击锁图标解锁')),
            ),
          ],
        ),
      );
    },
  );

  Widget _pausedMark(bool shown) => Positioned(
    right: 20,
    bottom: 128,
    child: IgnorePointer(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.short),
        curve: shown ? Motion.enter : Motion.exit,
        child: AnimatedScale(
          scale: shown ? 1 : .8,
          duration: Motion.of(context, Motion.short),
          curve: shown ? Motion.enter : Motion.exit,
          child: const PlayerPauseMark(),
        ),
      ),
    ),
  );

  Widget _streakBadge() {
    final forward = _streak > 0;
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
          tr('{0} {1} 秒', [forward ? tr('快进') : tr('快退'), _streak.abs() * 10]),
          style: AppDesign.of(context).cardTitle.copyWith(color: Colors.white),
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

  Widget _progress(bool visible) => PlaybackProgressBuilder(
    player: _session.player,
    active: visible,
    minInterval: const Duration(milliseconds: 200),
    builder: _progressSlider,
  );

  Widget _progressSlider(BuildContext context) {
    final state = _session.player.state;
    final duration = state.duration;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final generation = _session.videoGeneration;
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
      onChangeStart: _session.ready && duration > Duration.zero
          ? (_) {
              _hideTimer?.cancel();
              _hoverPosition.value = null;
              _seekTimer?.cancel();
              _seekTarget = null;
            }
          : null,
      onChanged: _session.ready && duration > Duration.zero
          ? (value) => setState(() => _seekValue = value)
          : null,
      onChangeEnd: (value) {
        if (generation != _session.videoGeneration) return;
        if (_session.ready && duration > Duration.zero) {
          _seekTarget = value;
          _seekTimer?.cancel();
          _seekTimer = Timer(const Duration(seconds: 2), () {
            if (mounted) setState(_endSeek);
          });
          unawaited(
            _session.seekTo(
              Duration(milliseconds: value.round()),
              manual: true,
            ),
          );
          setState(() {});
        } else {
          setState(_endSeek);
        }
        widget.onSurface();
        _scheduleHide();
      },
    );
    return PlayerProgress(
      slider: slider,
      elapsed: formatClock(Duration(milliseconds: position.round())),
      total: formatClock(duration),
      dragging: _seekValue != null && _seekTarget == null,
      availability: _session.danmaku.densityCurve,
      onHoverFraction: widget.touch
          ? null
          : (fraction) {
              _hoverPosition.value =
                  fraction == null ||
                      !_controlsVisible ||
                      !_session.ready ||
                      duration <= Duration.zero ||
                      _seekValue != null
                  ? null
                  : (fraction * max).round();
            },
    );
  }

  Widget _controls(BuildContext context, bool visible) {
    final session = _session;
    final muted = session.player.state.volume == 0;
    final playing = session.player.state.playing;
    final ready = session.ready;
    final showStatus =
        widget.fullscreen &&
        (session.preferences.showClock || session.preferences.showNetworkSpeed);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (showStatus)
          const Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 92,
            child: PlayerShade(top: true),
          ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 164,
          child: PlayerShade(),
        ),
        if (_lockable)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: PlayerLockButton(
                locked: false,
                onPressed: _lock,
                glass: false,
              ),
            ),
          ),
        if (showStatus)
          Positioned(
            top: 12,
            right: 12,
            child: IgnorePointer(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  if (session.preferences.showNetworkSpeed)
                    NetworkSpeedText(
                      session: session,
                      style: _statusStyle,
                      active: visible,
                    ),
                  if (session.preferences.showClock)
                    ClockText(style: _statusStyle, active: visible),
                ],
              ),
            ),
          ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: PlayerTransportDock(
            progress: _progress(visible),
            pinned: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!widget.touch) ...[
                  _popupTarget(
                    _Popup.volume,
                    PlayerAction(
                      icon: muted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      label: muted ? tr('取消静音') : tr('静音'),
                      glass: false,
                      onPressed: () => session.toggleMute(),
                    ),
                  ),
                  if (!widget.fullscreen)
                    PlayerAction(
                      icon: Icons.width_wide_rounded,
                      label: widget.wide ? tr('退出宽屏') : tr('宽屏'),
                      selected: widget.wide,
                      glass: false,
                      onPressed: widget.onWide,
                    ),
                ],
                PlayerAction(
                  icon: widget.fullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  label: widget.fullscreen ? tr('退出全屏') : tr('全屏'),
                  glass: false,
                  onPressed: _fullscreen,
                ),
              ],
            ),
            leading: [
              PlayerAction(
                icon: Icons.skip_previous_rounded,
                label: tr('上一集'),
                glass: false,
                onPressed: session.hasPrevious
                    ? () => unawaited(session.previous())
                    : null,
              ),
              PlayerAction(
                icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                label: playing ? tr('暂停') : tr('播放'),
                emphasized: ready,
                glass: false,
                iconSize: 28,
                onPressed: ready ? session.togglePlayback : null,
              ),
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
              if (widget.onEpisodes case final onEpisodes?)
                PlayerAction(
                  icon: Icons.playlist_play_rounded,
                  label: tr('选集'),
                  glass: false,
                  onPressed: () => _withSheet(onEpisodes),
                ),
              if (session.danmakuSupported)
                PlayerAction(
                  icon: session.danmakuEnabled
                      ? Icons.subtitles_rounded
                      : Icons.subtitles_off_rounded,
                  label: session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
                  selected: session.danmakuEnabled,
                  glass: false,
                  haptic: CineHaptic.selection,
                  onPressed: () => _change(session.toggleDanmaku),
                ),
              _popupTarget(
                _Popup.quality,
                PlayerAction(
                  label: tr('清晰度'),
                  text: session.qualityLabel,
                  glass: false,
                  onPressed: ready && !session.local
                      ? () => _showOptions(_Popup.quality)
                      : null,
                ),
              ),
              _popupTarget(
                _Popup.speed,
                PlayerAction(
                  label: tr('倍速'),
                  text: '${session.speed}x',
                  glass: false,
                  onPressed: ready ? () => _showOptions(_Popup.speed) : null,
                ),
              ),
              _popupTarget(
                _Popup.fit,
                PlayerAction(
                  icon: Icons.aspect_ratio_rounded,
                  label: tr('画面比例 · {0}', [session.videoFit.label]),
                  glass: false,
                  selected: session.videoFit != VideoFit.auto,
                  onPressed: () => _showOptions(_Popup.fit),
                ),
              ),
              if (widget.onMiniWindow != null)
                PlayerAction(
                  icon: Icons.picture_in_picture_alt_rounded,
                  label: tr('画中画'),
                  glass: false,
                  onPressed: _miniWindow,
                ),
              _popupTarget(
                _Popup.sleep,
                PlayerAction(
                  icon: Icons.bedtime_outlined,
                  label: sleepTimerLabel(session),
                  glass: false,
                  selected:
                      session.sleepAt != null || session.sleepAtEpisodeEnd,
                  onPressed: () => _showOptions(_Popup.sleep),
                ),
              ),
              if (!widget.touch && MediaControls.backgroundToggleSupported)
                PlayerAction(
                  icon: session.backgroundPlayback
                      ? Icons.headphones_rounded
                      : Icons.headphones_outlined,
                  label: session.backgroundPlayback
                      ? tr('关闭后台播放')
                      : tr('开启后台播放'),
                  glass: false,
                  selected: session.backgroundPlayback,
                  onPressed: () => _change(() async {
                    final next = !session.backgroundPlayback;
                    await session.setBackgroundPlayback(next);
                    if (mounted) {
                      widget.onSay(next ? tr('已开启后台播放') : tr('已关闭后台播放'));
                    }
                  }),
                ),
              if (!widget.touch && castSupported)
                PlayerAction(
                  icon: Icons.cast_rounded,
                  label: tr('投屏'),
                  glass: false,
                  onPressed: () => _withSheet(_cast),
                ),
              PlayerRouteAction(
                onPressed: () =>
                    _withSheet(() => showPlaybackRoutes(context, _session)),
              ),
              PlayerAction(
                icon: Icons.settings_rounded,
                label: tr('播放设置'),
                glass: false,
                onPressed: _showSettings,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _withSheet(Future<void> Function() open) async {
    if (_sheetOpen || _session.locked) return;
    _close();
    _sheetOpen = true;
    _hideTimer?.cancel();
    try {
      await open();
    } finally {
      _sheetOpen = false;
      if (mounted) _show();
    }
  }

  Future<void> _showSettings() => _withSheet(
    () => showPlayerSheet(
      context,
      (context) => PlaybackSettings(
        session: _session,
        onFailure: _saveFailed,
        onMiniWindow: widget.onMiniWindow == null
            ? null
            : () {
                Navigator.pop(context);
                _miniWindow();
              },
      ),
    ),
  );

  void _showOptions(_Popup popup) {
    if (!widget.touch) {
      _popup == popup ? _close() : _open(popup);
      return;
    }
    unawaited(_optionsSheet(popup));
  }

  Future<void> _optionsSheet(_Popup popup) => _withSheet(
    () => showPlayerSheet(context, (context) {
      final session = _session;
      final title = switch (popup) {
        _Popup.quality => tr('清晰度'),
        _Popup.speed => tr('倍速'),
        _Popup.fit => tr('画面比例'),
        _Popup.sleep => sleepTimerLabel(session),
        _Popup.volume => tr('音量'),
      };
      void change(Future<void> Function() apply) {
        Navigator.pop(context);
        unawaited(_change(apply));
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PlayerHeader(title: title, onClose: () => Navigator.pop(context)),
          Expanded(child: _choices(popup, change)),
        ],
      );
    }),
  );

  Widget _choices(_Popup popup, void Function(Future<void> Function()) change) {
    final session = _session;
    return switch (popup) {
      _Popup.speed => PlayerChoices<double>(
        values: playbackSpeeds.reversed.toList(),
        selected: session.speed,
        label: (value) => '${value}x',
        onSelected: (value) => change(() => session.setSpeed(value)),
      ),
      _Popup.quality => PlayerChoices<int>(
        values: [...session.qualities, 0],
        selected: session.quality,
        label: (value) => value == 0 ? tr('自动') : '${value}P',
        onSelected: (value) => change(() => session.setQuality(value)),
      ),
      _Popup.fit => PlayerChoices<VideoFit>(
        values: VideoFit.values,
        selected: session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => change(() => session.setVideoFit(value)),
      ),
      _Popup.sleep => PlayerChoices<SleepChoice>(
        values: sleepChoices,
        selected: sleepChoices.firstWhere((choice) => choice.selected(session)),
        label: (choice) => choice.label,
        onSelected: (choice) => change(() async => choice.apply(session)),
      ),
      _Popup.volume => _volume(context),
    };
  }

  TextStyle get _statusStyle => AppDesign.of(context).meta.copyWith(
    color: Colors.white,
    fontWeight: FontWeight.w600,
    shadows: const [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  Widget _popupTarget(_Popup popup, Widget child) {
    if (widget.touch) return child;
    final enabled = popup != _Popup.quality || !_session.local;
    return CompositedTransformTarget(
      link: _links[popup]!,
      child: MouseRegion(
        onEnter: enabled && _session.ready ? (_) => _open(popup) : null,
        onExit: (_) => _closeLater(),
        child: child,
      ),
    );
  }

  Widget _popupBody(BuildContext context, _Popup popup) => PlayerGlass(
    radius: playerPillRadius,
    padding: const EdgeInsets.all(6),
    child: popup == _Popup.volume
        ? _volume(context)
        : ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (MediaQuery.sizeOf(context).height - 208).clamp(
                96.0,
                300.0,
              ),
            ),
            child: SizedBox(width: 144, child: _choices(popup, _change)),
          ),
  );

  Widget _volume(BuildContext context) {
    final volume = _session.player.state.volume.clamp(
      0.0,
      _session.volumeLimit,
    );
    return SizedBox(
      width: 44,
      height: 156,
      child: Column(
        children: [
          Text(
            '${volume.round()}',
            style: AppDesign.of(context).meta.copyWith(color: Colors.white),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: -1,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: Colors.white,
                  thumbColor: Colors.white,
                  inactiveTrackColor: Colors.white.withValues(alpha: .25),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: ContainedSlider(
                  slider: Slider(
                    value: volume,
                    max: _session.volumeLimit,
                    semanticFormatterCallback: (value) =>
                        tr('音量 {0}%', [value.round()]),
                    onChanged: _session.setVolume,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint() => ValueListenableBuilder(
    valueListenable: widget.hint,
    builder: (context, hint, _) {
      return FadePresence(
        child: !_session.boosting && hint.isEmpty
            ? null
            : Align(
                alignment: const Alignment(0, -.5),
                child: _session.boosting
                    ? PlayerBoostBadge(
                        session: _session,
                        holding: _holding,
                        onSay: widget.onSay,
                      )
                    : IgnorePointer(child: PlayerHud(child: Text(hint))),
              ),
      );
    },
  );

  Widget _saveWarning(String warning) => Positioned(
    top: 12,
    left: 12,
    right: 12,
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
        child: PlayerSaveWarning(
          message: warning,
          retry: _session.saveProgress,
        ),
      ),
    ),
  );
}

class PlaybackProgressBuilder extends StatefulWidget {
  const PlaybackProgressBuilder({
    super.key,
    required this.player,
    required this.builder,
    this.active = true,
    this.listenBuffer = true,
    this.minInterval = Duration.zero,
  });
  final Player player;
  final WidgetBuilder builder;
  final bool active;
  final bool listenBuffer;
  final Duration minInterval;

  @override
  State<PlaybackProgressBuilder> createState() =>
      _PlaybackProgressBuilderState();
}

class _PlaybackProgressBuilderState extends State<PlaybackProgressBuilder> {
  final List<StreamSubscription<Duration>> _subscriptions = [];
  final Stopwatch _throttle = Stopwatch();
  Timer? _progressTimer;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player) ||
        oldWidget.active != widget.active ||
        oldWidget.listenBuffer != widget.listenBuffer ||
        oldWidget.minInterval != widget.minInterval) {
      _listen();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _cancel();
    if (!widget.active) return;
    final stream = widget.player.stream;
    final streams = [stream.position, if (widget.listenBuffer) stream.buffer];
    for (final changes in streams) {
      _subscriptions.add(changes.listen(_onProgress));
    }
  }

  void _onProgress(Duration _) {
    if (!mounted || !widget.active) return;
    final remaining = widget.minInterval - _throttle.elapsed;
    if (_throttle.isRunning && remaining > Duration.zero) {
      _progressTimer ??= Timer(remaining, _updateProgress);
      return;
    }
    _updateProgress();
  }

  void _updateProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!mounted || !widget.active) return;
    _throttle
      ..reset()
      ..start();
    setState(() {});
  }

  void _cancel() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _throttle
      ..stop()
      ..reset();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class PlaybackLoading extends StatelessWidget {
  const PlaybackLoading({super.key, required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            session.loadingMessage,
            style: AppDesign.of(context).body.copyWith(color: Colors.white),
          ),
        ],
      ),
    ),
  );
}

class PlaybackFailure extends StatelessWidget {
  const PlaybackFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });
  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Colors.black.withValues(alpha: .9),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.play_disabled_rounded,
                size: 48,
                color: colors.primary,
              ),
              const SizedBox(height: 16),
              Text(
                tr('暂时无法播放'),
                style: AppDesign.of(
                  context,
                ).sectionTitle.copyWith(color: Colors.white),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppLayoutWidth.compactDialog,
                ),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: AppDesign.of(context).body.copyWith(
                    color: Colors.white.withValues(alpha: .78),
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (session.loginRequired &&
                      sourceAccountAvailable(session.detail.drama.source))
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: () async {
                        if (await showSourceAccountLogin(
                              context,
                              source: session.detail.drama.source,
                            ) !=
                            null) {
                          await session.retry();
                        }
                      },
                      child: Text(tr('去登录')),
                    )
                  else
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: session.retry,
                      child: Text(
                        session.localFailure ? tr('重试本地播放') : tr('重试'),
                      ),
                    ),
                  if (!session.loginRequired && session.currentPosition > 0)
                    TextButton(
                      onPressed: session.retryFromStart,
                      child: Text(tr('从头播放')),
                    ),
                  if (session.localFailure)
                    TextButton(
                      onPressed: session.switchOnline,
                      child: Text(tr('改为在线播放')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PopupEnter extends StatelessWidget {
  const _PopupEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.short);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(
          scale: .9 + .1 * t,
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      ),
      child: child,
    );
  }
}
