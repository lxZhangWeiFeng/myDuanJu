import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import 'danmaku_availability.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_enhancement_settings.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'seek_preview.dart';
import 'subtitle_overlay.dart';

enum _Menu { speed, quality, fit }

final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

final _confirms = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
};

class TelevisionPlayerPage extends StatefulWidget {
  const TelevisionPlayerPage({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  State<TelevisionPlayerPage> createState() => _TelevisionPlayerPageState();
}

class _TelevisionPlayerPageState extends State<TelevisionPlayerPage>
    with WidgetsBindingObserver {
  final _surface = FocusNode(debugLabel: 'tv-player');
  final _bar = FocusNode(debugLabel: 'tv-player-bar');
  final _previous = FocusNode();
  final _play = FocusNode();
  final _next = FocusNode();
  final _danmaku = FocusNode();
  final _speed = FocusNode();
  final _quality = FocusNode();
  final _fit = FocusNode();
  final _episodePicker = FocusNode();
  final _playbackTools = FocusNode();
  bool _dialogOpen = false;
  final _retry = FocusNode();
  final _options = <FocusNode>[];
  final _links = {for (final menu in _Menu.values) menu: LayerLink()};
  StreamSubscription<bool>? _playing;
  Player? _bound;
  Timer? _hideTimer;
  Timer? _seekCommit;
  Timer? _seekDisplay;
  int? _boundGeneration;
  bool _visible = true;
  bool _failed = false;
  _Menu? _menu;
  Duration? _seekTarget;
  Duration _seekFrom = Duration.zero;
  int _seekOffset = 0;
  LogicalKeyboardKey? _seekKey;
  Duration _seekKeyStart = Duration.zero;
  bool _seekShown = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _changed();
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _play.requestFocus();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    unawaited(_playing?.cancel());
    _hideTimer?.cancel();
    _seekCommit?.cancel();
    _seekDisplay?.cancel();
    for (final node in [
      _surface,
      _bar,
      _previous,
      _play,
      _next,
      _danmaku,
      _speed,
      _quality,
      _fit,
      _episodePicker,
      _playbackTools,
      _retry,
      ..._options,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    if (_boundGeneration != _session.videoGeneration) {
      _boundGeneration = _session.videoGeneration;
      _seekCommit?.cancel();
      _seekDisplay?.cancel();
      _seekTarget = null;
      _seekShown = false;
      _seekOffset = 0;
    }
    final player = _session.player;
    if (!identical(player, _bound)) {
      _bound = player;
      unawaited(_playing?.cancel());
      _playing = player.stream.playing.listen((playing) {
        if (!mounted || _session.exiting) return;
        if (playing) {
          _scheduleHide();
        } else if (_session.paused || !_session.hasNext) {
          _reveal();
        }
        setState(() {});
      });
    }
    if (_menu case final menu? when !_menuEnabled(menu)) {
      _closeMenu(refocus: false);
    }
    final failed = _session.error != null;
    if (failed == _failed) return;
    _failed = failed;
    _closeMenu(refocus: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (failed) {
        _retry.requestFocus();
      } else {
        _reveal(force: true);
      }
    });
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted ||
          !_visible ||
          _menu != null ||
          _dialogOpen ||
          !_session.player.state.playing ||
          _session.error != null) {
        return;
      }
      _hide();
    });
  }

  void _hide() {
    _hideTimer?.cancel();
    _surface.requestFocus();
    setState(() => _visible = false);
  }

  void _reveal({bool force = false}) {
    if (_visible && !force) return _scheduleHide();
    setState(() => _visible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible && _menu == null) _play.requestFocus();
    });
    _scheduleHide();
  }

  void _back() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    }
  }

  void _tapSurface() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    } else {
      _reveal();
    }
  }

  void _doubleTapSurface() {
    if (_menu != null) _closeMenu();
    _session.togglePlayback();
  }

  Duration? _seekFraction(double dx, double width) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero || width <= 0) return null;
    final fraction = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (duration.inMilliseconds * fraction).round());
  }

  void _previewSeekAt(double dx, double width) {
    final target = _seekFraction(dx, width);
    if (target == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = target;
      _seekShown = true;
    });
  }

  void _commitPointerSeek([Duration? target]) {
    final resolved = target ?? _seekTarget;
    if (resolved == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = resolved;
      _seekShown = false;
    });
    unawaited(_session.seekTo(resolved, manual: true));
    _seekDisplay = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _seekTarget = null);
    });
  }

  void _step(int seconds) {
    final state = _session.player.state;
    final duration = state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    if (!(_seekCommit?.isActive ?? false)) {
      _seekFrom = _seekTarget ?? state.position;
      _seekOffset = 0;
    }
    _seekOffset += seconds;
    final target = _seekFrom.inMilliseconds + _seekOffset * 1000;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _seekCommit = Timer(const Duration(milliseconds: 500), _commitSeek);
    setState(() {
      _seekTarget = Duration(
        milliseconds: target.clamp(0, duration.inMilliseconds),
      );
      _seekShown = true;
    });
    if (_visible) _scheduleHide();
  }

  void _commitSeek() {
    final target = _seekTarget;
    if (target == null) return;
    unawaited(_session.seekTo(target, manual: true));
    _seekDisplay = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() {
        _seekShown = false;
        _seekTarget = null;
      });
    });
    setState(() {});
  }

  void _episode(int direction) {
    if (direction < 0) {
      unawaited(_session.previous());
    } else {
      unawaited(_session.next());
    }
    _reveal();
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
    }
  }

  List<FocusNode> get _row => [
    _previous,
    _play,
    _next,
    if (_session.danmakuSupported) _danmaku,
    _speed,
    _quality,
    if (!_session.audio) _fit,
    _episodePicker,
    _playbackTools,
  ];

  bool _enabled(FocusNode node) =>
      node == _previous && _session.hasPrevious ||
      node == _next && _session.hasNext ||
      node == _speed && _session.ready ||
      node == _quality && _session.ready && !_session.local ||
      node == _play ||
      node == _fit ||
      node == _danmaku ||
      node == _episodePicker ||
      node == _playbackTools;

  void _moveInRow(FocusNode from, int direction) {
    final row = _row;
    for (
      var index = row.indexOf(from) + direction;
      index >= 0 && index < row.length;
      index += direction
    ) {
      if (row[index].context != null && _enabled(row[index])) {
        return row[index].requestFocus();
      }
    }
  }

  Future<void> _withDialog(
    FocusNode returnTo,
    Future<void> Function() action,
  ) async {
    if (_dialogOpen) return;
    _dialogOpen = true;
    _hideTimer?.cancel();
    try {
      await action();
    } finally {
      _dialogOpen = false;
      if (mounted) {
        returnTo.requestFocus();
        _scheduleHide();
      }
    }
  }

  Future<void> _openEpisodes(BuildContext context) =>
      _withDialog(_episodePicker, () async {
        final index = await showDialog<int>(
          context: context,
          builder: (_) => PlayerRemoteShortcuts(
            child: _TelevisionEpisodes(
              episodes: _session.detail.episodes,
              current: _session.index,
            ),
          ),
        );
        if (mounted && index != null && index != _session.index) {
          await _session.play(index);
        }
      });

  Future<void> _openTools(BuildContext context) =>
      _withDialog(_playbackTools, () async {
        final action = await showDialog<int>(
          context: context,
          builder: (context) => PlayerRemoteShortcuts(
            child: SimpleDialog(
              title: Text(tr('播放设置')),
              children: [
                for (final (index, label) in [
                  sleepTimerLabel(_session),
                  tr('线路与换源'),
                  tr('片头片尾'),
                  tr('音轨与字幕'),
                  tr('撤销跳过片头'),
                  tr('倍速'),
                  tr('清晰度'),
                  tr('画面比例'),
                  _session.danmakuEnabled ? tr('关闭弹幕') : tr('开启弹幕'),
                ].indexed)
                  if ((index != 4 || _session.notice.value?.undo != null) &&
                      (index != 5 || _session.ready) &&
                      (index != 6 || _session.ready && !_session.local) &&
                      (index != 7 || !_session.audio) &&
                      (index != 8 || _session.danmakuSupported))
                    ListTile(
                      autofocus: index == 0,
                      title: Text(label),
                      onTap: () => Navigator.pop(context, index),
                    ),
              ],
            ),
          ),
        );
        if (!context.mounted || action == null) return;
        switch (action) {
          case 0:
            await showDialog<void>(
              context: context,
              builder: (context) => PlayerRemoteShortcuts(
                child: SimpleDialog(
                  title: Text(sleepTimerLabel(_session)),
                  children: [
                    for (final choice in sleepChoices)
                      ListTile(
                        selected: choice.selected(_session),
                        title: Text(choice.label),
                        autofocus: choice.selected(_session),
                        onTap: () {
                          choice.apply(_session);
                          Navigator.pop(context);
                        },
                      ),
                  ],
                ),
              ),
            );
          case 1:
            await showPlaybackRoutes(context, _session);
          case 2:
            await showDialog<void>(
              context: context,
              builder: (context) => PlayerRemoteShortcuts(
                child: AlertDialog(
                  title: Text(tr('片头片尾')),
                  scrollable: true,
                  content: SizedBox(
                    width: 480,
                    child: SkipPlaybackSettings(
                      session: _session,
                      onFailure: _saveFailure,
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr('关闭')),
                    ),
                  ],
                ),
              ),
            );
          case 3:
            await showPlayerSheet(
              context,
              (_) => PlayerRemoteShortcuts(
                child: PlaybackSettings(
                  session: _session,
                  onFailure: _saveFailure,
                ),
              ),
            );
          case 4:
            _session.undoSkipIntro();
          case 5 || 6 || 7:
            await _chooseToolOption(context, _Menu.values[action - 5]);
          case 8:
            await _change(_session.toggleDanmaku);
        }
      });

  Future<void> _chooseToolOption(BuildContext context, _Menu menu) async {
    if (!_menuEnabled(menu)) return;
    final selected = _selected(menu);
    final values = _values(menu);
    if (values.isEmpty) return;
    final initial = values.contains(selected) ? selected : values.first;
    final result = await showDialog<Object>(
      context: context,
      builder: (context) => PlayerRemoteShortcuts(
        child: SimpleDialog(
          title: Text(switch (menu) {
            _Menu.speed => tr('倍速'),
            _Menu.quality => tr('清晰度'),
            _Menu.fit => tr('画面比例'),
          }),
          children: [
            for (final value in values)
              ListTile(
                title: Text(_optionLabel(menu, value)),
                selected: value == selected,
                autofocus: value == initial,
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    );
    if (mounted && result != null && result != selected) {
      await _applyOption(menu, result);
    }
  }

  void _saveFailure() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  String _optionLabel(_Menu menu, Object value) => switch (menu) {
    _Menu.speed => '${value}x',
    _Menu.quality => value == 0 ? tr('自动') : '${value}P',
    _Menu.fit => (value as VideoFit).label,
  };

  List<Object> _values(_Menu menu) => switch (menu) {
    _Menu.speed => playbackSpeeds.reversed.toList(),
    _Menu.quality => {..._session.qualities, 0}.toList(),
    _Menu.fit => VideoFit.values,
  };

  Object _selected(_Menu menu) => switch (menu) {
    _Menu.speed => _session.speed,
    _Menu.quality => _session.quality,
    _Menu.fit => _session.videoFit,
  };

  FocusNode _button(_Menu menu) => switch (menu) {
    _Menu.speed => _speed,
    _Menu.quality => _quality,
    _Menu.fit => _fit,
  };

  bool _menuEnabled(_Menu menu) => switch (menu) {
    _Menu.speed => _session.ready,
    _Menu.quality => _session.ready && !_session.local,
    _Menu.fit => !_session.audio,
  };

  void _openMenu(_Menu menu) {
    if (!_menuEnabled(menu)) return;
    final values = _values(menu);
    if (values.isEmpty) return;
    while (_options.length < values.length) {
      _options.add(FocusNode());
    }
    _hideTimer?.cancel();
    setState(() => _menu = menu);
    final index = values.indexOf(_selected(menu));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menu == menu && _menuEnabled(menu)) {
        _options[index < 0 ? 0 : index].requestFocus();
      }
    });
  }

  void _closeMenu({bool refocus = true}) {
    final menu = _menu;
    if (menu == null) return;
    setState(() => _menu = null);
    if (refocus) _button(menu).requestFocus();
    _scheduleHide();
  }

  void _pick(_Menu menu, Object value) {
    _closeMenu();
    if (!_menuEnabled(menu)) return;
    unawaited(_applyOption(menu, value));
  }

  Future<void> _applyOption(_Menu menu, Object value) => _change(
    () => switch (menu) {
      _Menu.speed => _session.setSpeed(value as double),
      _Menu.quality => _session.setQuality(value as int),
      _Menu.fit => _session.setVideoFit(value as VideoFit),
    },
  );

  void _stepForKey(KeyEvent event, int direction) {
    if (event is KeyDownEvent || event.logicalKey != _seekKey) {
      _seekKey = event.logicalKey;
      _seekKeyStart = event.timeStamp;
    }
    final held = event.timeStamp - _seekKeyStart;
    final step = held >= const Duration(seconds: 2)
        ? 60
        : held >= const Duration(seconds: 1)
        ? 30
        : 10;
    _step(direction * step);
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) {
      if (event.logicalKey == _seekKey) _seekKey = null;
      return KeyEventResult.ignored;
    }
    if (_session.error != null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    switch (key) {
      case LogicalKeyboardKey.mediaPlayPause || LogicalKeyboardKey.space:
        if (down) _session.togglePlayback();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaPlay || LogicalKeyboardKey.mediaPause:
        if (down &&
            _session.player.state.playing !=
                (key == LogicalKeyboardKey.mediaPlay)) {
          _session.togglePlayback();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackNext:
        if (down) _episode(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (down) _episode(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaFastForward:
        _step(10);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaRewind:
        _step(-10);
        return KeyEventResult.handled;
    }
    if (_menu case final menu?) return _menuKey(menu, key);
    final horizontal = key == LogicalKeyboardKey.arrowLeft
        ? -1
        : key == LogicalKeyboardKey.arrowRight
        ? 1
        : 0;
    if (!_visible) {
      if (horizontal != 0) {
        _stepForKey(event, horizontal);
        return KeyEventResult.handled;
      }
      if (_arrows.contains(key) || _confirms.contains(key)) {
        if (down) _reveal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    _scheduleHide();
    final node = FocusManager.instance.primaryFocus;
    if (node == _bar) {
      if (horizontal != 0) {
        _stepForKey(event, horizontal);
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _play.requestFocus();
      } else if (_confirms.contains(key)) {
        if (down) _session.togglePlayback();
      } else if (key != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    if (node != null && _row.contains(node)) {
      if (horizontal != 0) {
        _moveInRow(node, horizontal);
      } else if (key == LogicalKeyboardKey.arrowUp) {
        _bar.requestFocus();
      }
    } else {
      _play.requestFocus();
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _menuKey(_Menu menu, LogicalKeyboardKey key) {
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    final count = _values(menu).length;
    final index = _options.indexWhere((node) => node.hasPrimaryFocus);
    final step = key == LogicalKeyboardKey.arrowUp
        ? -1
        : key == LogicalKeyboardKey.arrowDown
        ? 1
        : 0;
    final target = index < 0 ? 0 : (index + step).clamp(0, count - 1);
    _options[target].requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark
        ? theme
        : AppTheme.build(
            theme.colorScheme.primary,
            Brightness.dark,
            television: true,
          );
    return Theme(
      data: dark,
      child: ListenableBuilder(
        listenable: _session,
        builder: (context, _) {
          final failed = _session.error != null;
          return PopScope(
            canPop: failed || !_visible && _menu == null,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: Focus(
              focusNode: _surface,
              autofocus: true,
              onKeyEvent: _key,
              child: Scaffold(
                backgroundColor: Colors.black,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    PlayerVideo(
                      key: ValueKey(_session.player),
                      handle: widget.handle,
                      player: _session.player,
                      fit: _session.videoFit,
                    ),
                    DanmakuOverlay(
                      controller: _session.danmaku,
                      video: _session.videoSize,
                      fit: _session.videoFit,
                      style: _session.danmakuStyle,
                    ),
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: failed ? null : _tapSurface,
                        onDoubleTap: failed ? null : _doubleTapSurface,
                      ),
                    ),
                    FadePresence(
                      duration: Motion.short,
                      child: _session.loading || _session.awaitingFirstFrame
                          ? PlaybackLoading(session: _session)
                          : null,
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child:
                          _session.ready &&
                              !_session.awaitingFirstFrame &&
                              _session.stalled
                          ? const Center(child: CircularProgressIndicator())
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown
                          ? const _Shade(top: false)
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown ? _bubble() : null,
                    ),
                    if (_seekShown &&
                        _seekTarget != null &&
                        _seekDisplay?.isActive != true)
                      Positioned.fill(
                        bottom: 88,
                        child: IgnorePointer(
                          child: Align(
                            alignment: const Alignment(0, -.28),
                            child: SeekPreview(
                              session: _session,
                              positionMs: _seekTarget!.inMilliseconds,
                            ),
                          ),
                        ),
                      ),
                    if (!_visible && _seekShown)
                      _progress(bottom: 27, focusable: false),
                    PlaybackNoticeCapsule(session: _session),
                    ExcludeFocus(
                      excluding: !_visible || failed,
                      child: Visibility(
                        visible: _visible,
                        maintainState: true,
                        child: _controls(context),
                      ),
                    ),
                    if (_session.saveWarning case final warning?)
                      _saveWarning(warning),
                    if (_session.error case final error?)
                      PlaybackFailure(
                        session: _session,
                        error: error,
                        retryFocus: _retry,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final playing = _session.player.state.playing;
    final menu = _menu;
    final preferences = _session.preferences;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Shade(top: true),
        const _Shade(top: false),
        Positioned(
          left: televisionInset,
          right: televisionInset,
          top: 27,
          child: Row(
            spacing: 24,
            children: [
              Expanded(
                child: Text(
                  '${_session.detail.drama.title} ${_session.episode.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    shadows: [Shadow(color: Color(0x66000000), blurRadius: 3)],
                  ),
                ),
              ),
              if (_visible &&
                  (preferences.showNetworkSpeed || preferences.showClock)) ...[
                Row(
                  spacing: 16,
                  children: [
                    if (preferences.showNetworkSpeed)
                      NetworkSpeedText(session: _session, style: _statusStyle),
                    if (preferences.showClock)
                      const ClockText(style: _statusStyle),
                  ],
                ),
              ],
            ],
          ),
        ),
        _progress(bottom: 103, focusable: true),
        Positioned(
          left: televisionInset,
          right: televisionInset,
          bottom: 27,
          height: 60,
          child: LayoutBuilder(
            builder: (context, box) {
              final fontScale = MediaQuery.textScalerOf(context).scale(16) / 16;
              final room = (box.maxWidth - 285) / fontScale;
              return Row(
                spacing: room < 250 ? 6 : 12,
                children: [
                  _round(
                    _previous,
                    Icons.skip_previous_rounded,
                    tr('上一集'),
                    () => _episode(-1),
                  ),
                  _round(
                    _play,
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    playing ? tr('暂停') : tr('播放'),
                    _session.togglePlayback,
                    strong: true,
                  ),
                  _round(
                    _next,
                    Icons.skip_next_rounded,
                    tr('下一集'),
                    () => _episode(1),
                  ),
                  const Spacer(),
                  if (_session.danmakuSupported && room >= 450)
                    _pill(
                      _danmaku,
                      _session.danmakuEnabled ? tr('弹幕 开') : tr('弹幕 关'),
                      _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
                      () => unawaited(_change(_session.toggleDanmaku)),
                      color: _session.danmakuEnabled ? colors.primary : null,
                    ),
                  if (_menuEnabled(_Menu.speed) && room >= 115)
                    CompositedTransformTarget(
                      link: _links[_Menu.speed]!,
                      child: _pill(
                        _speed,
                        '${_session.speed}x',
                        tr('倍速'),
                        () => _openMenu(_Menu.speed),
                      ),
                    ),
                  if (_menuEnabled(_Menu.quality) && room >= 230)
                    CompositedTransformTarget(
                      link: _links[_Menu.quality]!,
                      child: _pill(
                        _quality,
                        _session.qualityLabel,
                        tr('清晰度'),
                        () => _openMenu(_Menu.quality),
                      ),
                    ),
                  if (!_session.audio && room >= 340)
                    CompositedTransformTarget(
                      link: _links[_Menu.fit]!,
                      child: _pill(
                        _fit,
                        tr('比例 {0}', [_session.videoFit.label]),
                        tr('画面比例'),
                        () => _openMenu(_Menu.fit),
                      ),
                    ),
                  _round(
                    _episodePicker,
                    Icons.view_module_outlined,
                    tr('选集'),
                    () => unawaited(_openEpisodes(context)),
                  ),
                  _round(
                    _playbackTools,
                    Icons.settings_outlined,
                    tr('播放设置'),
                    () => unawaited(_openTools(context)),
                  ),
                ],
              );
            },
          ),
        ),
        if (menu != null)
          Positioned(
            left: 0,
            top: 0,
            child: CompositedTransformFollower(
              link: _links[menu]!,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topRight,
              followerAnchor: Alignment.bottomRight,
              offset: const Offset(0, -20),
              child: _MenuEnter(key: ValueKey(menu), child: _menuBody(menu)),
            ),
          ),
      ],
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 1.3,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  Widget _bubble() {
    final forward = _seekOffset >= 0;
    return Align(
      alignment: const Alignment(0, -.07),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(CineRadius.radiusXL),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              size: CineIconSize.lg,
              color: Colors.white,
            ),
            Text(
              tr('{0} {1} 秒', [
                forward ? tr('快进') : tr('快退'),
                _seekOffset.abs(),
              ]),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progress({required double bottom, required bool focusable}) =>
      Positioned(
        left: televisionInset,
        right: televisionInset,
        bottom: bottom,
        height: 28,
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: !focusable || _visible,
          builder: (context) => ListenableBuilder(
            listenable: _bar,
            builder: (context, _) => _progressRow(
              focused: focusable && _bar.hasPrimaryFocus,
              focusable: focusable,
            ),
          ),
        ),
      );

  Widget _progressRow({required bool focused, required bool focusable}) {
    final colors = Theme.of(context).colorScheme;
    final state = _session.player.state;
    final duration = state.duration;
    final total = duration.inMilliseconds;
    final position = _seekTarget ?? state.position;
    double fraction(Duration value) =>
        total > 0 ? (value.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    final played = fraction(position);
    final thickness = focused
        ? 8.0
        : _seekShown
        ? 6.0
        : 4.0;
    final knob = focused
        ? 20.0
        : _seekShown
        ? 14.0
        : 0.0;
    const clock = TextStyle(
      color: Colors.white,
      fontSize: 16,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final track = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final x = width * played;
        final bar = Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            if (_session.danmaku.densityCurve.isNotEmpty)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: DanmakuAvailabilityPainter(
                      _session.danmaku.densityCurve,
                    ),
                  ),
                ),
              ),
            Container(
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .22),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: width * fraction(state.buffer),
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .38),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: x,
              height: thickness,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            if (knob > 0)
              Positioned(
                left: x - knob / 2,
                child: Container(
                  width: knob,
                  height: knob,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: focused
                        ? [
                            BoxShadow(
                              color: colors.primary.withValues(alpha: .45),
                              spreadRadius: 5,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
            if (focused)
              Positioned(
                left: x,
                bottom: 24,
                child: FractionalTranslation(
                  translation: const Offset(-.5, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(
                        CineRadius.radiusBadge,
                      ),
                      boxShadow: [
                        CineShadow.card(Theme.of(context).brightness),
                      ],
                    ),
                    child: Text(
                      formatClock(position),
                      style: const TextStyle(
                        color: Color(0xFF111111),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        if (!focusable) return bar;
        return GestureDetector(
          key: ValueKey(_session.videoGeneration),
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _commitPointerSeek(
            _seekFraction(details.localPosition.dx, width),
          ),
          onHorizontalDragStart: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragUpdate: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragEnd: (_) => _commitPointerSeek(),
          onHorizontalDragCancel: () => setState(() {
            _seekTarget = null;
            _seekShown = false;
          }),
          child: bar,
        );
      },
    );
    return Row(
      spacing: 16,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(position),
            style: clock.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: focusable
              ? Semantics(
                  label: tr('播放进度'),
                  value: formatClock(position),
                  child: Focus(focusNode: _bar, child: track),
                )
              : track,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(duration),
            textAlign: TextAlign.right,
            style: clock.copyWith(color: Colors.white.withValues(alpha: .72)),
          ),
        ),
      ],
    );
  }

  Widget _control(
    FocusNode node,
    String label,
    VoidCallback onPressed, {
    required ShapeBorder shape,
    required Widget Function(bool focused, bool enabled) builder,
  }) {
    final enabled = _enabled(node);
    return Semantics(
      label: label,
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      child: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final focused = enabled && node.hasPrimaryFocus;
          return AnimatedScale(
            scale: focused ? 1.08 : 1,
            duration: Motion.of(context, const Duration(milliseconds: 120)),
            curve: Motion.enter,
            child: InkWell(
              focusNode: node,
              canRequestFocus: enabled,
              onTap: enabled
                  ? () {
                      onPressed();
                      if (_menu == null && _visible) _scheduleHide();
                    }
                  : null,
              customBorder: shape,
              focusColor: Colors.transparent,
              hoverColor: Colors.transparent,
              highlightColor: Colors.transparent,
              splashColor: Colors.transparent,
              child: builder(focused, enabled),
            ),
          );
        },
      ),
    );
  }

  Decoration _look(bool focused, bool enabled, ShapeBorder shape, double rest) {
    final colors = Theme.of(context).colorScheme;
    return ShapeDecoration(
      shape: shape,
      color: focused
          ? colors.primary
          : Colors.white.withValues(alpha: enabled ? rest : .06),
      shadows: focused
          ? const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 20,
                offset: Offset(0, 6),
              ),
            ]
          : null,
    );
  }

  Color _ink(bool focused, bool enabled, [Color? color]) {
    if (focused) return Theme.of(context).colorScheme.onPrimary;
    if (!enabled) return Colors.white.withValues(alpha: .3);
    return color ?? Colors.white;
  }

  Widget _round(
    FocusNode node,
    IconData icon,
    String label,
    VoidCallback onPressed, {
    bool strong = false,
  }) {
    const shape = CircleBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        width: 52,
        height: 52,
        decoration: _look(focused, enabled, shape, strong ? .22 : .14),
        child: ToggleIconSwitcher(
          child: Icon(
            icon,
            key: ValueKey(icon),
            size: strong ? 24 : 22,
            color: _ink(focused, enabled),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    FocusNode node,
    String text,
    String label,
    VoidCallback onPressed, {
    Color? color,
  }) {
    const shape = StadiumBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: Alignment.center,
        decoration: _look(focused, enabled, shape, .14),
        child: Text(
          text,
          style: TextStyle(
            color: _ink(focused, enabled, color),
            fontSize: 17,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _menuBody(_Menu menu) {
    final colors = Theme.of(context).colorScheme;
    final values = _values(menu);
    final selected = _selected(menu);
    String label(Object value) => _optionLabel(menu, value);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xF018181A),
        borderRadius: BorderRadius.circular(CineRadius.radiusCard),
        boxShadow: [CineShadow.floating(Theme.of(context).brightness)],
      ),
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 2,
          children: [
            for (final (index, value) in values.indexed)
              ListenableBuilder(
                listenable: _options[index],
                builder: (context, _) {
                  final focused = _options[index].hasPrimaryFocus;
                  final current = value == selected;
                  final color = focused
                      ? colors.onPrimary
                      : current
                      ? colors.primary
                      : Colors.white.withValues(alpha: .88);
                  return Semantics(
                    label: label(value),
                    selected: current,
                    button: true,
                    excludeSemantics: true,
                    child: InkWell(
                      focusNode: _options[index],
                      onTap: () => _pick(menu, value),
                      borderRadius: BorderRadius.circular(CineRadius.radiusSM),
                      focusColor: Colors.transparent,
                      hoverColor: Colors.transparent,
                      highlightColor: Colors.transparent,
                      splashColor: Colors.transparent,
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.fromLTRB(12, 0, 18, 0),
                        decoration: BoxDecoration(
                          color: focused ? colors.primary : null,
                          borderRadius: BorderRadius.circular(
                            CineRadius.radiusSM,
                          ),
                        ),
                        child: Row(
                          spacing: 8,
                          children: [
                            SizedBox(
                              width: 18,
                              child: current
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: CineIconSize.md,
                                      color: color,
                                    )
                                  : null,
                            ),
                            Text(
                              label(value),
                              style: TextStyle(
                                color: color,
                                fontSize: 17,
                                fontWeight: current || focused
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _saveWarning(String warning) => Positioned(
    top: 27,
    left: televisionInset,
    right: televisionInset,
    child: Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: AppDesign.of(context).playerErrorSurface,
          borderRadius: BorderRadius.circular(CineRadius.radiusControl),
        ),
        child: Text(
          warning,
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
    ),
  );
}

class _TelevisionEpisodes extends StatefulWidget {
  const _TelevisionEpisodes({required this.episodes, required this.current});

  final List<Episode> episodes;
  final int current;

  @override
  State<_TelevisionEpisodes> createState() => _TelevisionEpisodesState();
}

class _TelevisionEpisodesState extends State<_TelevisionEpisodes> {
  static const _groupSize = 20;
  late int _group = widget.current ~/ _groupSize;
  final _previousGroup = FocusNode();
  final _nextGroup = FocusNode();

  @override
  void dispose() {
    _previousGroup.dispose();
    _nextGroup.dispose();
    super.dispose();
  }

  void _changeGroup(int step) {
    setState(() => _group += step);
    final atStart = _group == 0;
    final atEnd = (_group + 1) * _groupSize >= widget.episodes.length;
    final nextFocus = atStart || step > 0 && !atEnd
        ? _nextGroup
        : _previousGroup;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) nextFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final first = _group * _groupSize;
    final last = (first + _groupSize).clamp(first, widget.episodes.length);
    final initial = widget.current >= first && widget.current < last
        ? widget.current
        : first;
    return AlertDialog(
      title: Text(tr('选集')),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.episodes.length > _groupSize)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    focusNode: _previousGroup,
                    tooltip: tr('上一组选集'),
                    icon: const Icon(Icons.chevron_left_rounded),
                    onPressed: first == 0 ? null : () => _changeGroup(-1),
                  ),
                  Text('${first + 1}–$last'),
                  IconButton(
                    focusNode: _nextGroup,
                    tooltip: tr('下一组选集'),
                    icon: const Icon(Icons.chevron_right_rounded),
                    onPressed: last == widget.episodes.length
                        ? null
                        : () => _changeGroup(1),
                  ),
                ],
              ),
            Flexible(
              child: GridView.count(
                key: ValueKey(_group),
                shrinkWrap: true,
                crossAxisCount: 4,
                mainAxisExtent: 46,
                crossAxisSpacing: 8,
                mainAxisSpacing: 6,
                children: [
                  for (var index = first; index < last; index++)
                    OutlinedButton(
                      autofocus: index == initial,
                      onPressed: () => Navigator.pop(context, index),
                      child: Text(
                        widget.episodes[index].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('关闭')),
        ),
      ],
    );
  }
}

class _Shade extends StatelessWidget {
  const _Shade({required this.top});
  final bool top;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
      child: SizedBox(
        width: double.infinity,
        height: top ? 130 : 190,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: top
                  ? const [Color(0xA6000000), Color(0x00000000)]
                  : const [Color(0x00000000), Color(0xB3000000)],
            ),
          ),
        ),
      ),
    ),
  );
}

class _MenuEnter extends StatelessWidget {
  const _MenuEnter({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      curve: Motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(24 * (1 - t), 0),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
