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
import '../app_scope.dart';
import '../components/cine_pressable.dart';
import '../downloads/download_actions.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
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
import 'player_surface.dart';
import 'player_video.dart';
import 'seek_preview.dart';
import 'subtitle_overlay.dart';
import 'swipe_controls.dart';

const _maskHeight = 68.0;
const _episodeActionInset =
    (PlayerAction.defaultHitSize - PlayerAction.compactFaceSize) / 2;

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
  int? _boundGeneration;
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
    if (_holding) _session.endBoost();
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
    if (_boundGeneration != _session.videoGeneration) {
      _boundGeneration = _session.videoGeneration;
      _dragging = false;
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
        child: ExcludeFocus(
          excluding: !shown,
          child: ExcludeSemantics(excluding: !shown, child: content),
        ),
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
        if (page == _session.index + 1) {
          unawaited(_session.next());
        } else {
          unawaited(_session.play(page));
        }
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
      onDownload: (detail, episodes) {
        if (mounted) {
          unawaited(downloadEpisodes(context, widget.store, detail, episodes));
        }
      },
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
        PlayerHeader(title: tr('倍速'), onClose: () => Navigator.pop(context)),
        Expanded(
          child: PlayerChoices<double>(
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
              body: MouseRegion(
                onHover: (_) {
                  if (_idle) {
                    setState(_wake);
                  } else {
                    _wake();
                  }
                },
                child: Stack(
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
                    if (!_session.locked)
                      PlaybackNoticeCapsule(session: _session),
                    PlayerLockOverlay(
                      key: _lockOverlayKey,
                      locked: _session.locked,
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
                ? PlayerLoading(
                    session: session,
                    title: session.detail.episodes[index].label,
                    placeholder: !current,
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
              child: SizedBox(
                width: double.infinity,
                height: 130 + padding.top,
                child: const PlayerShade(top: true),
              ),
            ),
          ),
          trackInteraction: false,
        ),
        _chrome(
          IgnorePointer(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: double.infinity,
                height: 250 + bottom,
                child: const PlayerShade(),
              ),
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
                child: const PlayerPauseMark(),
              ),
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
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlayerFailure(
              session: session,
              error: error,
              padding: EdgeInsets.only(
                top: padding.top + 56,
                bottom: bottom + 144,
              ),
            ),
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
          left: left + 8,
          right: right + 8,
          top: padding.top + 4,
          child: _chrome(_header()),
        ),
        Positioned(
          left: left,
          right: right,
          top: padding.top,
          bottom: bottom,
          child: FadePresence(
            scaleFrom: .9,
            child: _dragging
                ? IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, -.36),
                      child: _seekBubble(_seekValue ?? 0),
                    ),
                  )
                : null,
          ),
        ),
        Positioned(
          key: const ValueKey('portrait-dock'),
          left: left + 12,
          right: right + 8,
          bottom: bottom + 8 - _episodeActionInset,
          child: _chrome(_dock(compact: compact)),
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
        Positioned(
          left: left,
          right: right,
          top: padding.top + 76,
          child: FadePresence(
            child: _holding || session.boosting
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
        if (_holding)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottom + _maskHeight,
            child: IgnorePointer(
              child: Padding(
                padding: EdgeInsets.only(bottom: bottom),
                child: Center(child: PlayerHud(child: _holdPrompt(locked))),
              ),
            ),
          ),
        FadePresence(
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: PlayerHud(child: Text(_hint)),
                  ),
                ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            top: padding.top + 64,
            left: left + 12,
            right: right + 12,
            child: PlayerSaveWarning(
              message: warning,
              retry: session.saveProgress,
            ),
          ),
      ],
    );
  }

  Widget _holdPrompt(bool locked) {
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
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppDesign.of(context).cardTitle.copyWith(color: Colors.white),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        Icon(
          !_lockArmed
              ? Icons.fast_forward_rounded
              : locked
              ? Icons.lock_open_rounded
              : Icons.lock_rounded,
          size: CineIconSize.regular,
          color: Colors.white,
        ),
        Flexible(child: message),
      ],
    );
  }

  Future<void> _openRoutes() async {
    setState(() => _sheets++);
    try {
      await showPlaybackRoutes(context, _session);
    } finally {
      if (mounted) setState(() => _sheets--);
    }
  }

  Widget _header() => Row(
    spacing: 2,
    children: [
      PlayerAction(
        icon: Icons.arrow_back_rounded,
        label: tr('返回'),
        glass: false,
        onPressed: () => unawaited(Navigator.maybePop(context)),
      ),
      if (PlayerHomeButton.available(context))
        const PlayerHomeButton(glass: false),
      Expanded(
        child: PlayerTitle(
          title: _session.detail.drama.title,
          episode: _session.episode.label,
        ),
      ),
      PlayerRouteAction(onPressed: _openRoutes),
      PlayerAction(
        icon: Icons.more_vert_rounded,
        label: tr('播放设置'),
        glass: false,
        onPressed: _openSettings,
      ),
    ],
  );

  Widget _dock({required bool compact}) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Align(alignment: Alignment.centerRight, child: _rail(compact)),
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsets.only(right: 4),
        child: _progress(context),
      ),
      _episodeActions(),
    ],
  );

  Widget _rail(bool compact) {
    final session = _session;
    final speed = '${session.speed}x';
    final actions = [
      PlayerFollowAction(
        store: widget.store,
        drama: session.detail.drama,
        glass: false,
        showCaption: true,
      ),
      PlayerAction(
        label: tr('倍速：{0}', [speed]),
        text: speed,
        glass: false,
        selected: session.speed != 1,
        onPressed: _openSpeed,
      ),
      if (session.danmakuSupported)
        PlayerAction(
          icon: session.danmakuEnabled
              ? Icons.subtitles_rounded
              : Icons.subtitles_off_rounded,
          label: session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
          glass: false,
          haptic: CineHaptic.selection,
          onPressed: _toggleDanmaku,
        ),
      if (isTouchPlatform(context))
        PlayerLockButton(locked: false, onPressed: _lock, glass: false),
    ];
    return compact
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: 4, children: actions),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: actions,
          );
  }

  Widget _episodeActions() {
    final session = _session;
    final label = tr('选集 · 第 {0} / {1} 集', [
      session.index + 1,
      session.detail.episodes.length,
    ]);
    return Row(
      spacing: 4,
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: PlayerAction(
              icon: Icons.view_list_rounded,
              iconSize: CineIconSize.sm,
              label: label,
              text: label,
              compactFace: true,
              onPressed: _openEpisodes,
            ),
          ),
        ),
        if (session.detail.seasons.isNotEmpty)
          PlayerAction(
            icon: Icons.layers_rounded,
            label: tr('选择季'),
            iconSize: CineIconSize.md,
            compactFace: true,
            onPressed: () => _openSeasons(reopenEpisodes: false),
          ),
        if (widget.onFullscreen case final onFullscreen?)
          PlayerAction(
            icon: Icons.fullscreen_rounded,
            label: tr('全屏'),
            iconSize: CineIconSize.md,
            compactFace: true,
            onPressed: () {
              setState(_wake);
              onFullscreen();
            },
          ),
      ],
    );
  }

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
    final time = SeekPreview(
      session: _session,
      positionMs: value.round(),
      child: label,
    );
    return PlayerHud(child: time);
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
        _wake();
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
      },
    );
    final elapsed = formatClock(Duration(milliseconds: position.round()));
    final total = formatClock(duration);
    final dragging = _dragging;
    return PlayerProgress(
      slider: slider,
      elapsed: elapsed,
      total: total,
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
        value: duration > 0
            ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
            : 0,
        minHeight: 2,
        color: Theme.of(context).colorScheme.primary,
        backgroundColor: Colors.white.withValues(alpha: .2),
      );
    },
  );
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
  final void Function(DramaDetail detail, List<Episode> episodes) onDownload;

  @override
  State<EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<EpisodeSheet> {
  final _selection = EpisodeDownloadSelection();
  Set<int> get _selected => _selection.indexes;
  bool get _selecting => _selection.active;

  PlaybackSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _session.addListener(_changed);
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    _selection.invalidate(context, _session.detail);
    setState(() {});
  }

  void _select(bool selecting) =>
      setState(() => _selection.reset(selecting ? _session.detail : null));

  @override
  Widget build(BuildContext context) {
    final episodes = _session.detail.episodes;
    final all = _selected.length == episodes.length;
    void toggleAll() => setState(() {
      all
          ? _selected.clear()
          : _selected.addAll(List.generate(episodes.length, (i) => i));
    });
    void download() {
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      final detail = _session.detail;
      final chosen = _selection.resolve(context, detail);
      if (chosen == null || chosen.isEmpty) return _select(false);
      _selection.reset();
      route.navigator!.pop();
      widget.onDownload(detail, chosen);
    }

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(false);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PlayerHeader(
            title: _selecting ? tr('下载选集') : tr('选集'),
            subtitle: tr('共 {0} 集', [episodes.length]),
            onClose: _selecting ? null : () => Navigator.pop(context),
            actions: [
              if (!_selecting && widget.canDownload)
                PlayerAction(
                  icon: Icons.download_rounded,
                  label: tr('下载选集'),
                  glass: false,
                  onPressed: () => _select(true),
                ),
            ],
          ),
          Expanded(
            child: EpisodeGrid(
              header: !_selecting && _session.detail.seasons.isNotEmpty
                  ? _seasonBar(context)
                  : null,
              episodes: episodes,
              current: _session.index,
              selecting: _selecting,
              selected: _selected,
              touch: isTouchPlatform(context),
              cineGlass: true,
              onSelectionChanged: () => setState(() {}),
              onPick: (index) {
                Navigator.pop(context);
                if (index != _session.index) {
                  unawaited(_session.play(index));
                }
              },
            ),
          ),
          if (_selecting)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: PlayerBatchBar(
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: PlayerAction(
        icon: Icons.layers_rounded,
        label: '${tr('选择季')} · $title · $count',
        text: '$title · $count',
        onPressed: open,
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
    final seasons = session.detail.seasons;
    final playing = session.detail.drama.id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlayerHeader(
          title: tr('选择季'),
          subtitle: tr('共 {0} 季', [seasons.length]),
          onClose: () => Navigator.pop(context),
        ),
        Flexible(
          child: SafeArea(
            top: false,
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              itemCount: seasons.length,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 170,
                mainAxisExtent:
                    MediaQuery.textScalerOf(
                      context,
                    ).scale(16).clamp(16.0, 60.0) +
                    32,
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

                return PlayerAction(
                  label: current
                      ? '${season.label} · ${tr('正在播放')}'
                      : season.label,
                  text: season.label,
                  icon: current ? Icons.equalizer_rounded : null,
                  selected: current,
                  haptic: CineHaptic.selection,
                  onPressed: current ? null : pick,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
