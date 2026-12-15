import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../android/components/cine_pressable.dart';
import '../android/player/android_player_chrome.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/android_design.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/follow_button.dart';
import 'danmaku_overlay.dart';
import 'episode_grid.dart';
import 'fade_presence.dart';
import 'mini_player.dart';
import 'playback_sheets.dart';
import 'playback_handle.dart';
import 'player_home_button.dart';
import 'player_lock.dart';
import 'player_surface.dart';
import 'player_input.dart';
import 'player_video.dart';
import 'swipe_controls.dart';

const _maskHeight = 68.0;

String _status(Drama drama) =>
    drama.releaseLabel == tr('状态未知') ? '' : '${drama.releaseLabel} · ';

class PortraitPlayerPage extends StatefulWidget {
  const PortraitPlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onShortcutFullscreen,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final VoidCallback? onShortcutFullscreen;
  final VoidCallback? onMiniWindow;

  @override
  State<PortraitPlayerPage> createState() => _PortraitPlayerPageState();
}

class _PortraitPlayerPageState extends State<PortraitPlayerPage>
    with WidgetsBindingObserver {
  late final _pages = PageController(initialPage: _session.index);
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.portrait,
    onFullscreen: widget.onShortcutFullscreen ?? widget.onFullscreen,
    onHint: _say,
  );
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _lockOverlayKey = GlobalKey<PlayerLockOverlayState>();
  Player? _bound;
  Timer? _hintTimer;
  String _hint = '';
  bool _scrolling = false;
  bool _edgeHinted = false;
  bool _holding = false;
  int _sheets = 0;
  bool _lockArmed = false;
  int _heldIndex = -1;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  Timer? _seekTimer;
  Timer? _idleTimer;
  bool _idle = false;
  bool _quietSwitch = false;
  late bool _lastPaused = _session.paused;
  late int _lastIndex = _session.index;
  bool _immersive = false;
  EdgeInsets _bars = EdgeInsets.zero;
  final _pointers = <int, Offset>{};
  double? _pinchFrom;
  double _pinchBase = 1;
  double _zoom = 1;
  bool _snapping = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _bind();
    _wake();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hintTimer?.cancel();
    _seekTimer?.cancel();
    _idleTimer?.cancel();
    if (_immersive) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    _pages.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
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
        }
      }),
    );
    for (final changes in [stream.duration, stream.buffering, stream.playing]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
  }

  void _changed() {
    _bind();
    if (_holding && _session.index != _heldIndex) _pressEnd();
    if (!_scrolling &&
        _pages.hasClients &&
        _pages.page?.round() != _session.index) {
      _pages.jumpToPage(_session.index);
    }
    _refresh();
  }

  void _wake() {
    _idleTimer?.cancel();
    _idle = false;
    _quietSwitch = false;
    _idleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _idle = true);
    });
  }

  bool get _chromeShown =>
      !_session.locked &&
      !_scrolling &&
      (!_session.store.playbackPreferences.autoHideControls ||
          !_idle ||
          _dragging ||
          _sheets > 0 ||
          _session.paused ||
          _session.error != null ||
          (_session.loading || _session.awaitingFirstFrame) && !_quietSwitch);

  void _lock() {
    if (_holding) _pressEnd();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    _say(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _wake();
    _say(tr('已解锁'));
  }

  void _syncSystemBars() {
    final immersive =
        !desktopPlatform &&
        _session.store.playbackPreferences.hideSystemBars &&
        !_chromeShown;
    if (immersive == _immersive) return;
    _immersive = immersive;
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  Widget _chrome(Widget child, {bool trackInteraction = true}) {
    final shown = _chromeShown;
    final content = trackInteraction
        ? Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              if (!_dragging) _wake();
            },
            child: child,
          )
        : child;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.medium),
        curve: Motion.standard,
        child: isAndroidUi(context)
            ? ExcludeFocus(
                excluding: !shown,
                child: ExcludeSemantics(excluding: !shown, child: content),
              )
            : content,
      ),
    );
  }

  void _refresh() {
    if (_session.exiting) return;
    final switched = _session.index != _lastIndex;
    if (_session.paused != _lastPaused || switched) {
      final quiet = switched && _idle && !_session.paused;
      _lastPaused = _session.paused;
      _lastIndex = _session.index;
      if (quiet) {
        _quietSwitch = true;
      } else {
        _wake();
      }
    }
    if (mounted) setState(() {});
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  bool _scrolled(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _edgeHinted = false;
      setState(() => _scrolling = true);
    } else if (notification is ScrollUpdateNotification && _scrolling) {
      if (!_edgeHinted && metrics.pixels < metrics.minScrollExtent - 40) {
        _edgeHinted = true;
        unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
        _say(tr('已经是第一集'));
      } else if (!_edgeHinted &&
          metrics.pixels > metrics.maxScrollExtent + 40) {
        _edgeHinted = true;
        unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
        _say(tr('已经是最后一集'));
      }
    } else if (notification is ScrollEndNotification) {
      final page = (metrics.pixels / metrics.viewportDimension).round();
      if (_scrolling) setState(() => _scrolling = false);
      if (page != _session.index &&
          page >= 0 &&
          page < _session.detail.episodes.length) {
        unawaited(_session.play(page));
        setState(_wake);
      }
    }
    return false;
  }

  double _fitWidth(VideoFit fit, Size video) => fit
      .size(
        MediaQuery.sizeOf(context),
        video,
        MediaQuery.devicePixelRatioOf(context),
      )
      .width;

  (double, double) get _zoomRange {
    final video = _session.videoSize;
    if (video == null || _session.audio || MediaQuery.sizeOf(context).isEmpty) {
      return (1, 1);
    }
    final width = _fitWidth(_session.videoFit, video);
    return (
      _fitWidth(VideoFit.auto, video) / width,
      _fitWidth(VideoFit.crop, video) / width,
    );
  }

  bool get _pinching => _pinchFrom != null;

  double get _span {
    final [first, second, ...] = _pointers.values.toList();
    return (first - second).distance;
  }

  void _pointerDown(PointerDownEvent event) {
    if (_session.locked) return;
    _pointers[event.pointer] = event.position;
    if (_pointers.length != 2) return;
    if (_holding) _pressEnd();
    setState(() {
      _pinchFrom = math.max(_span, 1);
      _pinchBase = _zoom;
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_session.locked) return;
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final from = _pinchFrom;
    if (from == null || _pointers.length != 2) return;
    final (low, high) = _zoomRange;
    setState(() => _zoom = (_pinchBase * _span / from).clamp(low, high));
  }

  void _pointerUp(PointerEvent event) {
    final from = _pinchFrom;
    if (from != null && _pointers.length == 2) _settleZoom();
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty && from != null) setState(() => _pinchFrom = null);
  }

  void _settleZoom() {
    final fit = _session.videoFit;
    final video = _session.videoSize;
    final (low, high) = _zoomRange;
    final threshold = fit == VideoFit.crop
        ? high - (high - low) * .3
        : low + (high - low) * .3;
    final target =
        video == null || high - low <= .01 || (_zoom - _pinchBase).abs() < .05
        ? fit
        : _zoom > threshold
        ? VideoFit.crop
        : VideoFit.auto;
    if (target == fit) return setState(() => _zoom = 1);
    setState(() {
      _snapping = true;
      _zoom *= _fitWidth(fit, video!) / _fitWidth(target, video);
    });
    unawaited(
      _session.setVideoFit(target).catchError((Object _) => _saveFailed()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _snapping = false;
        _zoom = 1;
      });
    });
    unawaited(HapticFeedback.selectionClick());
    _say(target == VideoFit.crop ? tr('画面比例：裁切，双指捏合恢复') : tr('画面比例：自动'));
  }

  void _pressStart(LongPressStartDetails details, double width) {
    if (!_session.ready) return;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final leftGuard = math.max(viewPadding.left, 20.0);
    final rightGuard = math.max(viewPadding.right, 20.0);
    final x = details.localPosition.dx;
    if (x < leftGuard || x > width - rightGuard) return;
    if (!_session.boostLocked) _session.holdBoost();
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    setState(() {
      _holding = true;
      _heldIndex = _session.index;
      _lockArmed = false;
    });
  }

  void _pressMove(LongPressMoveUpdateDetails details) {
    if (!_holding) return;
    final height = MediaQuery.sizeOf(context).height;
    final armed =
        details.localOffsetFromOrigin.dy >= height / 3 ||
        details.globalPosition.dy >= height - _bars.bottom - _maskHeight;
    if (armed != _lockArmed) {
      unawaited(HapticFeedback.selectionClick());
      setState(() => _lockArmed = armed);
    }
  }

  void _pressEnd() {
    if (!_holding) return;
    if (_lockArmed) {
      _session.setBoostLocked(!_session.boostLocked);
    } else if (!_session.boostLocked) {
      _session.endBoost();
    }
    setState(() {
      _holding = false;
      _lockArmed = false;
    });
  }

  Future<void> _sheet(WidgetBuilder builder, {bool fitContent = false}) async {
    setState(() => _sheets++);
    try {
      await showPlayerSheet(
        context,
        builder,
        fitContent: fitContent,
        barrierColor: Colors.transparent,
      );
    } finally {
      if (mounted) setState(() => _sheets--);
    }
  }

  Future<void> _openSettings() => _sheet(
    (_) => PlaybackSettings(
      session: _session,
      onFailure: _saveFailed,
      onMiniWindow: widget.onMiniWindow,
    ),
  );

  Future<void> _openEpisodes() => _sheet(
    (_) => EpisodeSheet(
      session: _session,
      onSeasons: () => unawaited(_openSeasons()),
      canDownload:
          AppScope.of(context).repository.supportsDownloads &&
          widget.store.canDownload,
      onDownload: (indexes) => unawaited(
        downloadEpisodes(context, widget.store, _session.detail, [
          for (final index in indexes) _session.detail.episodes[index],
        ]),
      ),
    ),
  );

  Future<void> _openSeasons({bool reopenEpisodes = true}) async {
    DramaSeason? picked;
    await _sheet(
      fitContent: true,
      (_) =>
          SeasonSheet(session: _session, onSeason: (season) => picked = season),
    );
    if (!mounted) return;
    if (picked case final season?) {
      await _playSeason(season);
    } else if (reopenEpisodes) {
      await _openEpisodes();
    }
  }

  Future<void> _openSpeed() => _sheet(
    (context) => Column(
      children: [
        AndroidPlayerHeader(
          title: tr('倍速'),
          onClose: () => Navigator.pop(context),
        ),
        Expanded(
          child: AndroidPlayerChoices<double>(
            values: playbackSpeeds,
            selected: _session.speed,
            label: (speed) => '${speed}x',
            onSelected: (speed) async {
              Navigator.pop(context);
              try {
                await _session.setSpeed(speed);
              } catch (_) {
                _saveFailed();
              }
            },
          ),
        ),
      ],
    ),
  );

  Future<void> _toggleDanmaku() async {
    try {
      await _session.toggleDanmaku();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openSynopsis(String description) => _sheet(
    (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AndroidPlayerHeader(
          title: tr('简介'),
          subtitle: _session.detail.drama.title,
          onClose: () => Navigator.pop(context),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: SelectableText(
              description,
              style: AndroidDesign.of(context).body,
            ),
          ),
        ),
      ],
    ),
    fitContent: true,
  );

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  @override
  Widget build(BuildContext context) {
    final dark = playerTheme(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: Theme(
        data: dark,
        child: DesktopPlayerShortcuts(
          controller: _inputs,
          repeatSeek: false,
          child: PopScope(
            canPop: !_session.locked,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) {
                _lockOverlayKey.currentState?.reveal();
                _say(tr('已锁定，点击锁图标解锁'));
              }
            },
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Listener(
                    onPointerDown: _pointerDown,
                    onPointerMove: _pointerMove,
                    onPointerUp: _pointerUp,
                    onPointerCancel: _pointerUp,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _scrolled,
                      child: PageView.builder(
                        controller: _pages,
                        scrollDirection: Axis.vertical,
                        physics: _pinching || _session.locked
                            ? const NeverScrollableScrollPhysics()
                            : const _PagePhysics(),
                        itemCount: _session.detail.episodes.length,
                        itemBuilder: _page,
                      ),
                    ),
                  ),
                  RepaintBoundary(
                    child: IgnorePointer(
                      ignoring: _scrolling,
                      child: _controls(context),
                    ),
                  ),
                  PlayerLockOverlay(
                    key: _lockOverlayKey,
                    locked: _session.locked,
                    cineGlass: true,
                    alignments: const [Alignment.topRight],
                    padding: EdgeInsets.only(
                      top: _bars.top + 6,
                      right: _bars.right + 12,
                    ),
                    onUnlock: _unlock,
                    onBlocked: () => _say(tr('已锁定，点击锁图标解锁')),
                  ),
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _sheets > 0 ? 1 : 0,
                      duration: Motion.of(context, Motion.medium),
                      child: const ColoredBox(color: Colors.black54),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context, int index) {
    final session = _session;
    final current = index == session.index;
    final player = current
        ? session.player
        : index == session.standbyIndex
        ? session.standby
        : null;
    final waiting =
        player == null ||
        current && (session.loading || session.awaitingFirstFrame);
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: !_session.locked,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (player != null)
            RepaintBoundary(
              child: ClipRect(
                child: AnimatedScale(
                  scale: _zoom,
                  duration: _pinching || _snapping
                      ? Duration.zero
                      : Motion.of(context, Motion.medium),
                  curve: Motion.standard,
                  child: PlayerVideo(
                    key: ValueKey(player),
                    handle: widget.handle,
                    player: player,
                    fit: session.videoFit,
                  ),
                ),
              ),
            ),
          FadePresence(
            duration: Motion.short,
            child: waiting
                ? isAndroidUi(context)
                      ? AndroidPlayerLoading(
                          session: session,
                          title: session.detail.episodes[index].label,
                          placeholder: !current,
                        )
                      : ColoredBox(
                          color: Colors.black,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 16,
                              children: [
                                Text(
                                  tr('第 {0} 集', [
                                    session.detail.episodes[index].number,
                                  ]),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (current) const CircularProgressIndicator(),
                              ],
                            ),
                          ),
                        )
                : null,
          ),
          if (current) ...[
            DanmakuOverlay(
              key: const ValueKey('danmaku'),
              controller: session.danmaku,
              video: session.videoSize,
              fit: session.videoFit,
              style: session.danmakuStyle,
              topLimit: (session.videoSize?.aspectRatio ?? 0) > 1
                  ? math.max(_bars.top, MediaQuery.paddingOf(context).top) + 56
                  : null,
            ),
            SwipeControls(
              key: const ValueKey('gestures'),
              session: session,
              cineGlass: true,
              enabled: !_pinching && !_session.locked,
              child: LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _pinching || _session.locked
                      ? null
                      : session.togglePlayback,
                  onLongPressStart: _pinching || _session.locked
                      ? null
                      : (details) => _pressStart(details, constraints.maxWidth),
                  onLongPressMoveUpdate: _session.locked ? null : _pressMove,
                  onLongPressEnd: _session.locked ? null : (_) => _pressEnd(),
                  onLongPressCancel: _session.locked ? null : _pressEnd,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final session = _session;
    final live = MediaQuery.paddingOf(context);
    final padding = _bars = EdgeInsets.only(
      left: live.left,
      top: math.max(_bars.top, live.top),
      right: live.right,
      bottom: math.max(_bars.bottom, live.bottom),
    );
    final left = padding.left;
    final right = padding.right;
    final bottom = padding.bottom;
    final locked = session.boostLocked;
    final cine = isAndroidUi(context);
    final compact =
        session.error != null ||
        MediaQuery.sizeOf(context).height - padding.vertical < 500;
    _syncSystemBars();
    return Stack(
      fit: StackFit.expand,
      children: [
        _chrome(
          IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: cine
                  ? SizedBox(
                      width: double.infinity,
                      height: 130 + padding.top,
                      child: const AndroidPlayerShade(top: true),
                    )
                  : _Shade(height: 130 + padding.top, top: true),
            ),
          ),
          trackInteraction: false,
        ),
        _chrome(
          IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: cine
                  ? SizedBox(
                      width: double.infinity,
                      height: 250 + bottom,
                      child: const AndroidPlayerShade(),
                    )
                  : _Shade(height: 220 + bottom, top: false),
            ),
          ),
          trackInteraction: false,
        ),
        Center(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity:
                  session.ready && !session.awaitingFirstFrame && session.paused
                  ? 1
                  : 0,
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              child: AnimatedScale(
                scale:
                    session.ready &&
                        !session.awaitingFirstFrame &&
                        session.paused
                    ? 1
                    : .8,
                duration: Motion.of(context, Motion.short),
                curve: Motion.enter,
                child: cine
                    ? const SizedBox.square(
                        dimension: 72,
                        child: AndroidPlayerGlass(
                          radius: playerPillRadius,
                          child: Center(
                            child: Icon(Icons.play_arrow_rounded, size: 44),
                          ),
                        ),
                      )
                    : Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .35),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 44,
                          color: Colors.white.withValues(alpha: .9),
                        ),
                      ),
              ),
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
          duration: Motion.medium,
          child: switch (session.error) {
            final error? =>
              cine
                  ? Padding(
                      padding: EdgeInsets.only(
                        top: padding.top + 60,
                        bottom: bottom + 186,
                      ),
                      child: AndroidPlayerFailure(
                        session: session,
                        error: error,
                      ),
                    )
                  : PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        if (bottom > 0)
          Positioned(
            key: const ValueKey('system-gesture-guard'),
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: session.locked ? null : session.togglePlayback,
              onVerticalDragStart: session.locked ? null : (_) {},
            ),
          ),
        Positioned(
          key: const ValueKey('header'),
          left: left + (cine ? 12 : 4),
          right: right + 12,
          top: padding.top + (cine ? 4 : 0),
          height: 56,
          child: _chrome(cine ? _androidHeader() : _header()),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom + (cine ? 140 : 148),
          child: FadePresence(
            scaleFrom: .9,
            child: _dragging
                ? IgnorePointer(
                    child: Center(child: _seekBubble(_seekValue ?? 0)),
                  )
                : null,
          ),
        ),
        if (cine)
          Positioned(
            key: const ValueKey('android-dock'),
            left: left + 12,
            right: right + 12,
            bottom: bottom + 12,
            child: _chrome(_androidDock(compact: compact)),
          )
        else
          Positioned(
            key: const ValueKey('progress'),
            left: left + 16,
            right: right + 16,
            bottom: bottom + 68,
            child: _chrome(_progress(context)),
          ),
        if (!_chromeShown &&
            !_scrolling &&
            !session.locked &&
            session.store.playbackPreferences.progressLine)
          Positioned(
            left: 0,
            right: 0,
            bottom: bottom,
            height: 2,
            child: RepaintBoundary(
              child: IgnorePointer(child: _thinProgress(context)),
            ),
          ),
        if (!cine)
          Positioned(
            key: const ValueKey('episodes'),
            left: left + 16,
            right: right + (widget.onFullscreen == null ? 16 : 68),
            bottom: bottom + 16,
            height: 44,
            child: _chrome(_episodeStrip()),
          ),
        if (widget.onFullscreen case final onFullscreen? when !cine)
          Positioned(
            key: const ValueKey('fullscreen'),
            right: right + 16,
            bottom: bottom + 16,
            width: 44,
            height: 44,
            child: _chrome(
              IconButton(
                onPressed: () {
                  setState(_wake);
                  onFullscreen();
                },
                icon: const Icon(Icons.fullscreen_rounded),
                color: Colors.white,
                tooltip: tr('全屏'),
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: .14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: padding.top + 76,
          child: FadePresence(
            child: _holding || session.boosting
                ? Center(
                    child: _holding
                        ? IgnorePointer(child: _boostBadge(locked: false))
                        : _boostBadge(locked: locked),
                  )
                : null,
          ),
        ),
        if (_holding)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom + _maskHeight,
            child: IgnorePointer(
              child: cine
                  ? Padding(
                      padding: EdgeInsets.only(bottom: bottom),
                      child: Center(
                        child: AndroidPlayerHud(
                          child: _holdPrompt(locked, cine: true),
                        ),
                      ),
                    )
                  : ColoredBox(
                      color: Colors.black,
                      child: Padding(
                        padding: EdgeInsets.only(bottom: bottom),
                        child: _holdPrompt(locked, cine: false),
                      ),
                    ),
            ),
          ),
        FadePresence(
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
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              _hint,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                              ),
                            ),
                          ),
                  ),
                ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            top: padding.top + 64,
            left: left + 12,
            right: right + 12,
            child: cine
                ? AndroidPlayerSaveWarning(
                    message: warning,
                    retry: session.saveProgress,
                  )
                : Material(
                    color: const Color(0xE6322424),
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              warning,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: session.saveProgress,
                            child: Text(tr('重试保存')),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _holdPrompt(bool locked, {required bool cine}) {
    final message = Text(
      tr(
        switch ((_lockArmed, locked)) {
          (true, true) => '松手取消 {0}',
          (true, false) => '松手锁定 {0}',
          (false, true) => '下滑松手取消 {0}',
          (false, false) => '下滑松手锁定 {0}',
        },
        [_session.store.playbackPreferences.boostLabel],
      ),
      maxLines: cine ? 2 : null,
      overflow: cine ? TextOverflow.ellipsis : null,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
    );
    return Row(
      mainAxisSize: cine ? MainAxisSize.min : MainAxisSize.max,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        Icon(
          !_lockArmed
              ? Icons.fast_forward_rounded
              : locked
              ? Icons.lock_open_rounded
              : Icons.lock_rounded,
          size: 20,
          color: Colors.white,
        ),
        cine ? Flexible(child: message) : message,
      ],
    );
  }

  Widget _androidHeader() => AndroidPlayerGlass(
    radius: playerPillRadius,
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Row(
      spacing: 2,
      children: [
        AndroidPlayerAction(
          icon: Icons.arrow_back_rounded,
          label: tr('返回'),
          glass: false,
          onPressed: () => unawaited(Navigator.maybePop(context)),
        ),
        if (PlayerHomeButton.available(context)) const PlayerHomeButton(),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  _session.detail.drama.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AndroidDesign.of(context).cardTitle,
                ),
              ),
              Text(
                _session.episode.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AndroidDesign.of(
                  context,
                ).meta.copyWith(color: playerMuted),
              ),
            ],
          ),
        ),
        AndroidPlayerAction(
          icon: Icons.more_vert_rounded,
          label: tr('播放设置'),
          glass: false,
          onPressed: _openSettings,
        ),
      ],
    ),
  );

  Widget _androidDock({required bool compact}) {
    final session = _session;
    final drama = session.detail.drama;
    final description = drama.description.trim();
    final rail = [
      AndroidPlayerFollowAction(
        store: widget.store,
        drama: drama,
        glass: false,
      ),
      if (!compact)
        AndroidPlayerAction(
          icon: Icons.view_list_rounded,
          label: tr('选集'),
          glass: false,
          onPressed: _openEpisodes,
        ),
      AndroidPlayerAction(
        icon: Icons.speed_rounded,
        label: tr('倍速'),
        glass: false,
        onPressed: _openSpeed,
      ),
      if (session.danmakuSupported)
        AndroidPlayerAction(
          icon: session.danmakuEnabled
              ? Icons.subtitles_rounded
              : Icons.subtitles_off_rounded,
          label: session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
          glass: false,
          selected: session.danmakuEnabled,
          haptic: CineHaptic.selection,
          onPressed: _toggleDanmaku,
        ),
      PlayerLockButton(locked: false, onPressed: _lock, cineGlass: true),
    ];
    final synopsis = description.isEmpty
        ? null
        : AndroidPlayerAction(
            icon: Icons.notes_rounded,
            label: tr('简介'),
            text: tr('简介'),
            onPressed: () => _openSynopsis(description),
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (compact)
          Align(
            alignment: Alignment.centerRight,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: AndroidPlayerGlass(
                radius: playerPillRadius,
                child: Row(children: [?synopsis, ...rail]),
              ),
            ),
          )
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    if (synopsis != null) ...[
                      IgnorePointer(
                        child: Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            shadows: [
                              Shadow(color: Colors.black, blurRadius: 8),
                            ],
                          ),
                        ),
                      ),
                      synopsis,
                    ],
                  ],
                ),
              ),
              AndroidPlayerGlass(
                radius: playerPillRadius,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(mainAxisSize: MainAxisSize.min, children: rail),
              ),
            ],
          ),
        AndroidPlayerGlass(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: _progress(context),
        ),
        Row(
          spacing: 6,
          children: [
            Expanded(
              child: AndroidPlayerAction(
                icon: Icons.view_list_rounded,
                label:
                    '${tr('选集')} · ${tr('共 {0} 集', [session.detail.episodes.length])}',
                text: tr('共 {0} 集', [session.detail.episodes.length]),
                onPressed: _openEpisodes,
              ),
            ),
            if (session.detail.seasons.isNotEmpty)
              AndroidPlayerAction(
                icon: Icons.layers_rounded,
                label: tr('选择季'),
                onPressed: () => _openSeasons(reopenEpisodes: false),
              ),
            if (widget.onFullscreen case final onFullscreen?)
              AndroidPlayerAction(
                icon: Icons.fullscreen_rounded,
                label: tr('全屏'),
                onPressed: () {
                  setState(_wake);
                  onFullscreen();
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _header() {
    final session = _session;
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    return Row(
      spacing: 2,
      children: [
        IconButton(
          onPressed: () => unawaited(Navigator.maybePop(context)),
          icon: const Icon(Icons.arrow_back_rounded),
          color: Colors.white,
          tooltip: tr('返回'),
          style: IconButton.styleFrom(fixedSize: const Size.square(48)),
        ),
        if (PlayerHomeButton.available(context)) const PlayerHomeButton(),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.detail.drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  shadows: shadow,
                ),
              ),
              Text(
                session.episode.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: .78),
                  fontSize: 12,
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
          activeColor: Theme.of(context).colorScheme.primaryFixedDim,
        ),
        IconButton(
          onPressed: () {
            setState(_wake);
            unawaited(_openSettings());
          },
          icon: const Icon(Icons.more_vert_rounded),
          color: Colors.white,
          tooltip: tr('播放设置'),
          style: IconButton.styleFrom(fixedSize: const Size.square(44)),
        ),
        if (!desktopPlatform) PlayerLockButton(locked: false, onPressed: _lock),
      ],
    );
  }

  Widget _seekBubble(double value) {
    final time = Text.rich(
      TextSpan(
        text: formatClock(Duration(milliseconds: value.round())),
        children: [
          TextSpan(
            text: ' / ${formatClock(_session.player.state.duration)}',
            style: TextStyle(color: Colors.white.withValues(alpha: .6)),
          ),
        ],
      ),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 22,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
    return isAndroidUi(context)
        ? AndroidPlayerHud(child: time)
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: time,
          );
  }

  Widget _progress(BuildContext context) => RepaintBoundary(
    child: PlaybackProgressBuilder(
      player: _session.player,
      active: _chromeShown,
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
    final dragging = _dragging;
    final colors = Theme.of(context).colorScheme;
    final timeStyle = TextStyle(
      color: Colors.white.withValues(alpha: .82),
      fontSize: 11,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
      shadows: const [Shadow(color: Color(0x80000000), blurRadius: 4)],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.35,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  formatClock(Duration(milliseconds: position.round())),
                  style: timeStyle,
                ),
                Text(
                  formatClock(duration),
                  style: timeStyle.copyWith(
                    color: Colors.white.withValues(alpha: .65),
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: isAndroidUi(context) ? 48 : 30,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: dragging ? 6 : 3,
              padding: EdgeInsets.zero,
              activeTrackColor: colors.primary,
              thumbColor: colors.primary,
              inactiveTrackColor: Colors.white.withValues(alpha: .25),
              secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: dragging ? 10 : 6,
              ),
              overlayShape: SliderComponentShape.noOverlay,
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: ContainedSlider(
              slider: Slider(
                value: position,
                max: max,
                secondaryTrackValue: state.buffer.inMilliseconds
                    .toDouble()
                    .clamp(0.0, max),
                semanticFormatterCallback: (value) =>
                    formatClock(Duration(milliseconds: value.round())),
                onChangeStart: seekable
                    ? (value) {
                        _seekTimer?.cancel();
                        _seekTarget = null;
                        unawaited(
                          HapticFeedback.selectionClick().catchError(
                            (Object _) {},
                          ),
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
                  _dragging = false;
                  _wake();
                  if (seekable) {
                    _seekTarget = value;
                    _seekTimer?.cancel();
                    _seekTimer = Timer(const Duration(seconds: 2), () {
                      if (mounted) setState(_endSeek);
                    });
                    unawaited(
                      session.seekTo(Duration(milliseconds: value.round())),
                    );
                    setState(() {});
                  } else {
                    setState(_endSeek);
                  }
                },
              ),
            ),
          ),
        ),
      ],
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
        value: duration > 0
            ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
            : 0,
        minHeight: 2,
        color: Theme.of(context).colorScheme.primary,
        backgroundColor: Colors.white.withValues(alpha: .2),
      );
    },
  );

  Widget _episodeStrip() {
    final drama = _session.detail.drama;
    final count = _session.detail.episodes.length;
    final status = _status(drama);
    return Material(
      color: Colors.white.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openEpisodes,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
          child: Row(
            spacing: 8,
            children: [
              const Icon(
                Icons.view_list_rounded,
                size: 18,
                color: Colors.white,
              ),
              Text(
                tr('选集'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Expanded(
                child: Text(
                  tr('· {0}共 {1} 集', [status, count]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 14,
                  ),
                ),
              ),
              const Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 20,
                color: Colors.white,
              ),
            ],
          ),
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
          size: 16,
          color: Colors.white,
        ),
        Text(
          locked ? tr('{0} 已锁定 · 点击取消', [boost]) : tr('{0}播放中', [boost]),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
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
          borderRadius: BorderRadius.circular(16),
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
}

class _PagePhysics extends BouncingScrollPhysics {
  const _PagePhysics({super.parent});

  @override
  _PagePhysics applyTo(ScrollPhysics? ancestor) =>
      _PagePhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring =>
      SpringDescription.withDampingRatio(mass: .5, stiffness: 400, ratio: 1);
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
          colors: [
            Color(top ? 0x99000000 : 0xB3000000),
            Color(top ? 0x3D000000 : 0x4D000000),
            const Color(0x00000000),
          ],
        ),
      ),
    ),
  );
}

class EpisodeSheet extends StatefulWidget {
  const EpisodeSheet({
    super.key,
    required this.session,
    required this.onSeasons,
    required this.canDownload,
    required this.onDownload,
  });
  final PlaybackSession session;
  final VoidCallback onSeasons;
  final bool canDownload;
  final ValueChanged<List<int>> onDownload;

  @override
  State<EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<EpisodeSheet> {
  final _selected = <int>{};
  bool _selecting = false;

  PlaybackSession get _session => widget.session;

  void _select(bool selecting) => setState(() {
    _selecting = selecting;
    _selected.clear();
  });

  @override
  Widget build(BuildContext context) {
    final episodes = _session.detail.episodes;
    final all = _selected.length == episodes.length;
    final cine = isAndroidUi(context);
    void toggleAll() => setState(() {
      all
          ? _selected.clear()
          : _selected.addAll(List.generate(episodes.length, (i) => i));
    });
    void download() {
      final indexes = _selected.toList()..sort();
      Navigator.pop(context);
      widget.onDownload(indexes);
    }

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(false);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (cine)
            AndroidPlayerHeader(
              title: _selecting ? tr('下载选集') : tr('选集'),
              subtitle: tr('共 {0} 集', [episodes.length]),
              onClose: _selecting ? null : () => Navigator.pop(context),
              actions: [
                if (!_selecting && widget.canDownload)
                  AndroidPlayerAction(
                    icon: Icons.download_rounded,
                    label: tr('下载选集'),
                    glass: false,
                    onPressed: () => _select(true),
                  ),
              ],
            )
          else
            SheetHeader(
              children: _selecting
                  ? [
                      Expanded(
                        child: Text(
                          tr('已选 {0} 集', [_selected.length]),
                          style: sheetTitle,
                        ),
                      ),
                      TextButton(
                        onPressed: () => _select(false),
                        child: Text(tr('取消')),
                      ),
                      TextButton(
                        onPressed: toggleAll,
                        child: Text(all ? tr('取消全选') : tr('全选')),
                      ),
                      FilledButton(
                        onPressed: _selected.isEmpty ? null : download,
                        child: Text(tr('下载')),
                      ),
                    ]
                  : [
                      Expanded(child: Text(tr('选集'), style: sheetTitle)),
                      if (widget.canDownload)
                        IconButton(
                          onPressed: () => _select(true),
                          icon: const Icon(Icons.download_rounded),
                          tooltip: tr('下载选集'),
                        ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                        tooltip: tr('关闭'),
                      ),
                    ],
            ),
          Expanded(
            child: ListenableBuilder(
              listenable: _session,
              builder: (context, _) => EpisodeGrid(
                header: !_selecting && _session.detail.seasons.isNotEmpty
                    ? _seasonBar(context)
                    : null,
                episodes: episodes,
                current: _session.index,
                selecting: _selecting,
                selected: _selected,
                touch: true,
                cineGlass: cine,
                onSelectionChanged: () => setState(() {}),
                onPick: (index) {
                  Navigator.pop(context);
                  if (index != _session.index) {
                    unawaited(_session.play(index));
                  }
                },
              ),
            ),
          ),
          if (cine && _selecting)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: AndroidPlayerBatchBar(
                count: _selected.length,
                all: all,
                onCancel: () => _select(false),
                onToggleAll: toggleAll,
                onDownload: _selected.isEmpty ? null : download,
              ),
            ),
        ],
      ),
    );
  }

  Widget _seasonBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final seasons = _session.detail.seasons;
    final current = seasons
        .where((season) => season.drama.id == _session.detail.drama.id)
        .firstOrNull;
    final title = current?.label ?? tr('系列多季');
    final count = tr('共 {0} 季', [seasons.length]);
    void open() {
      Navigator.pop(context);
      widget.onSeasons();
    }

    if (isAndroidUi(context)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: AndroidPlayerAction(
          icon: Icons.layers_rounded,
          label: '${tr('选择季')} · $title · $count',
          text: '$title · $count',
          onPressed: open,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Material(
        color: colors.surfaceContainerHighest.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
              child: Row(
                spacing: 8,
                children: [
                  Icon(Icons.layers_rounded, size: 18, color: colors.primary),
                  Text(
                    current?.label ?? tr('系列多季'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      tr('共 {0} 季', [seasons.length]),
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SeasonSheet extends StatelessWidget {
  const SeasonSheet({super.key, required this.session, required this.onSeason});
  final PlaybackSession session;
  final ValueChanged<DramaSeason> onSeason;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final seasons = session.detail.seasons;
    final playing = session.detail.drama.id;
    final cine = isAndroidUi(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cine)
          AndroidPlayerHeader(
            title: tr('选择季'),
            subtitle: tr('共 {0} 季', [seasons.length]),
            onClose: () => Navigator.pop(context),
          )
        else
          SheetHeader(
            children: [
              Expanded(child: Text(tr('选择季'), style: sheetTitle)),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
                tooltip: tr('关闭'),
              ),
            ],
          ),
        Flexible(
          child: SafeArea(
            top: false,
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              itemCount: seasons.length,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: cine ? 170 : 120,
                mainAxisExtent: cine
                    ? MediaQuery.textScalerOf(
                            context,
                          ).scale(16).clamp(16, 60).toDouble() +
                          32
                    : 48,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemBuilder: (context, index) {
                final season = seasons[index];
                final current = season.drama.id == playing;
                void pick() {
                  onSeason(season);
                  Navigator.pop(context);
                }

                if (cine) {
                  return AndroidPlayerAction(
                    label: current
                        ? '${season.label} · ${tr('正在播放')}'
                        : season.label,
                    text: season.label,
                    icon: current ? Icons.equalizer_rounded : null,
                    selected: current,
                    haptic: CineHaptic.selection,
                    onPressed: current ? null : pick,
                  );
                }
                return Material(
                  color: current
                      ? colors.primaryContainer
                      : colors.surfaceContainerHighest.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: current ? null : pick,
                    child: Center(
                      child: Text(
                        season.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: current
                              ? colors.onPrimaryContainer
                              : colors.onSurface,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
