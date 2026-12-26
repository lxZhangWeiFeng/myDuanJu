import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../playback_session.dart';
import '../android/player/android_player_chrome.dart';
import '../theme/android_design.dart';
import 'fade_presence.dart';
import 'seek_preview.dart';
import 'player_surface.dart';

const _seekSpan = 120000;
const _seekCancelDistance = 60.0;
const _levelSensitivity = 1.5;
const _levelDispatchStep = 0.015;
const _episodeSwipeDistance = 60.0;

enum _Level { brightness, volume }

class SwipeControls extends StatefulWidget {
  const SwipeControls({
    super.key,
    required this.session,
    this.enabled = true,
    this.levels = false,
    this.episodes = false,
    this.edgeGuard = true,
    this.cineGlass = false,
    required this.child,
  });
  final PlaybackSession session;
  final bool enabled;
  final bool levels;
  final bool episodes;
  final bool edgeGuard;
  final bool cineGlass;
  final Widget child;

  @override
  State<SwipeControls> createState() => _SwipeControlsState();
}

class _SwipeControlsState extends State<SwipeControls> {
  Offset? _seekDown;
  Offset? _verticalDown;
  int? _seekFrom;
  int? _seekGeneration;
  double _seekOffset = 0;
  double _seekStartY = 0;
  bool _seekCancelled = false;
  _Level? _level;
  double? _value;
  double? _dispatchedValue;
  bool _levelEdgeHit = false;
  double _pending = 0;
  double? _episodeOffset;
  int _lastEpisodeStep = 0;

  PlaybackSession get _session => widget.session;

  @override
  void didUpdateWidget(SwipeControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        oldWidget.session != _session ||
        _seekFrom != null && _seekGeneration != _session.videoGeneration) {
      _seekCancel();
    }
    if (widget.enabled) return;
    _levelEnd();
    _episodeCancel();
  }

  int get _duration => _session.player.state.duration.inMilliseconds;

  int get _seekTarget => (_seekFrom! + _seekOffset).round().clamp(0, _duration);

  bool _inEdgeGuard(Offset point, {required bool vertical}) {
    final size = context.size;
    if (size == null) return false;
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final left = math.max(widget.edgeGuard ? viewPadding.left : 0.0, 20.0);
    final right = math.max(widget.edgeGuard ? viewPadding.right : 0.0, 20.0);
    if (point.dx < left || point.dx > size.width - right) return true;
    if (!widget.edgeGuard && !vertical) return false;
    final top = math.max(viewPadding.top, 24.0);
    final bottom = math.max(viewPadding.bottom, 28.0);
    return point.dy < top || point.dy > size.height - bottom;
  }

  void _seekStart(DragStartDetails details) {
    if (!_session.ready || _duration <= 0) return;
    if (_inEdgeGuard(_seekDown ?? details.localPosition, vertical: false)) {
      return;
    }
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    setState(() {
      _seekGeneration = _session.videoGeneration;
      _seekFrom = _session.player.state.position.inMilliseconds;
      _seekOffset = 0;
      _seekStartY = details.localPosition.dy;
      _seekCancelled = false;
    });
  }

  void _seekUpdate(DragUpdateDetails details) {
    final from = _seekFrom;
    if (from == null) return;
    final cancelled =
        _seekStartY - details.localPosition.dy >= _seekCancelDistance;
    if (cancelled != _seekCancelled) {
      unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
      setState(() => _seekCancelled = cancelled);
      if (cancelled) return;
    }
    if (cancelled) return;
    final span = math.min(_duration, _seekSpan);
    final offset = _seekOffset + details.delta.dx / context.size!.width * span;
    setState(
      () => _seekOffset = offset.clamp(-from, _duration - from).toDouble(),
    );
  }

  void _seekEnd(DragEndDetails _) {
    _seekDown = null;
    if (_seekFrom == null) return;
    final cancelled = _seekCancelled;
    final target = _seekTarget;
    setState(() {
      _seekFrom = null;
      _seekCancelled = false;
    });
    if (!cancelled && _seekGeneration == _session.videoGeneration) {
      unawaited(_session.seekTo(Duration(milliseconds: target), manual: true));
    }
  }

  void _seekCancel() {
    _seekDown = null;
    if (_seekFrom != null) {
      setState(() {
        _seekFrom = null;
        _seekCancelled = false;
      });
    }
  }

  Future<void> _levelStart(DragStartDetails details) async {
    final down = _verticalDown ?? details.localPosition;
    if (_inEdgeGuard(down, vertical: true)) return;
    final level = down.dx < context.size!.width / 2
        ? _Level.brightness
        : _Level.volume;
    setState(() {
      _level = level;
      _value = null;
      _dispatchedValue = null;
      _levelEdgeHit = false;
      _pending = 0;
    });
    final value = await (level == _Level.brightness
        ? AppDevice.brightness()
        : AppDevice.volume());
    if (!mounted || _level != level || _value != null) return;
    if (value == null) return setState(() => _level = null);
    _dispatchedValue = value;
    _apply(value + _pending, force: true);
  }

  void _levelUpdate(DragUpdateDetails details) {
    if (_level == null) return;
    final delta = -details.delta.dy / context.size!.height * _levelSensitivity;
    if (_value case final value?) {
      _apply(value + delta);
    } else {
      _pending += delta;
    }
  }

  void _apply(double value, {bool force = false}) {
    final next = value.clamp(0.0, 1.0);
    final atEdge = next == 0.0 || next == 1.0;
    if (atEdge && !_levelEdgeHit && _value != null && _value != next) {
      _levelEdgeHit = true;
      unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
    } else if (!atEdge) {
      _levelEdgeHit = false;
    }
    setState(() => _value = next);
    final last = _dispatchedValue;
    if (!force &&
        !atEdge &&
        last != null &&
        (next - last).abs() < _levelDispatchStep) {
      return;
    }
    _dispatchLevel(next);
  }

  void _dispatchLevel(double value) {
    final level = _level;
    if (level == null) return;
    _dispatchedValue = value;
    unawaited(
      level == _Level.brightness
          ? AppDevice.setBrightness(value)
          : AppDevice.setVolume(value),
    );
  }

  void _levelEnd() {
    _verticalDown = null;
    if (_level == null) return;
    final value = _value;
    if (value != null && value != _dispatchedValue) _dispatchLevel(value);
    setState(() {
      _level = null;
      _value = null;
      _dispatchedValue = null;
      _levelEdgeHit = false;
    });
  }

  int get _episodeStep {
    final offset = _episodeOffset ?? 0;
    if (offset.abs() < _episodeSwipeDistance) return 0;
    return offset < 0 ? 1 : -1;
  }

  void _episodeStart(DragStartDetails details) {
    if (_inEdgeGuard(_verticalDown ?? details.localPosition, vertical: true)) {
      return;
    }
    setState(() {
      _episodeOffset = 0;
      _lastEpisodeStep = 0;
    });
  }

  void _episodeUpdate(DragUpdateDetails details) {
    final offset = _episodeOffset;
    if (offset == null) return;
    setState(() => _episodeOffset = offset + details.delta.dy);
    final step = _episodeStep;
    if (step != _lastEpisodeStep) {
      _lastEpisodeStep = step;
      if (step != 0) {
        unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
      }
    }
  }

  void _episodeEnd(DragEndDetails _) {
    final step = _episodeStep;
    _episodeCancel();
    if (step == 1) unawaited(_session.next());
    if (step == -1) unawaited(_session.previous());
  }

  void _episodeCancel() {
    _verticalDown = null;
    if (_episodeOffset != null) {
      setState(() {
        _episodeOffset = null;
        _lastEpisodeStep = 0;
      });
    }
  }

  String? _episodeLabel() => switch (_episodeStep) {
    1 => _session.hasNext ? tr('松手播放下一集') : tr('已经是最后一集'),
    -1 => _session.hasPrevious ? tr('松手播放上一集') : tr('已经是第一集'),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final seek =
        widget.enabled &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final levels = seek && widget.levels;
    final episodes = seek && !levels && widget.episodes;
    final episodeLabel = _episodeLabel();
    final level = _level;
    final value = _value;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onHorizontalDragDown: seek
              ? (details) => _seekDown = details.localPosition
              : null,
          onHorizontalDragStart: seek ? _seekStart : null,
          onHorizontalDragUpdate: seek ? _seekUpdate : null,
          onHorizontalDragEnd: seek ? _seekEnd : null,
          onHorizontalDragCancel: seek ? _seekCancel : null,
          onVerticalDragDown: levels || episodes
              ? (details) => _verticalDown = details.localPosition
              : null,
          onVerticalDragStart: levels
              ? (details) => unawaited(_levelStart(details))
              : episodes
              ? _episodeStart
              : null,
          onVerticalDragUpdate: levels
              ? _levelUpdate
              : episodes
              ? _episodeUpdate
              : null,
          onVerticalDragEnd: levels
              ? (_) => _levelEnd()
              : episodes
              ? _episodeEnd
              : null,
          onVerticalDragCancel: levels
              ? _levelEnd
              : episodes
              ? _episodeCancel
              : null,
          child: widget.child,
        ),
        FadePresence(
          child: _seekFrom != null
              ? _badge(
                  _seekCancelled
                      ? _seekLabel()
                      : SeekPreview(
                          session: _session,
                          positionMs: _seekTarget,
                          child: _seekLabel(),
                        ),
                )
              : level != null && value != null
              ? _badge(_levelBar(level, value))
              : episodeLabel != null
              ? _badge(
                  Text(
                    episodeLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              : null,
        ),
      ],
    );
  }

  Widget _badge(Widget child) => IgnorePointer(
    child: Align(
      alignment: const Alignment(0, -.4),
      child: widget.cineGlass && isAndroidUi(context)
          ? AndroidPlayerHud(child: child)
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: .5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: child,
            ),
    ),
  );

  Widget _seekLabel() {
    if (_seekCancelled) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          const Icon(Icons.close_rounded, size: 20, color: Color(0xFFFF8A80)),
          Text(
            tr('松手取消快进'),
            style: const TextStyle(
              color: Color(0xFFFF8A80),
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      );
    }
    final duration = _duration;
    final target = _seekTarget;
    final deltaSeconds = ((target - _seekFrom!) / 1000).round();
    final deltaText = deltaSeconds == 0
        ? '0s'
        : deltaSeconds > 0
        ? '+${deltaSeconds}s'
        : '${deltaSeconds}s';
    final progress = duration > 0 ? (target / duration).clamp(0.0, 1.0) : 0.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Text.rich(
          TextSpan(
            text: formatClock(Duration(milliseconds: target)),
            children: [
              TextSpan(
                text: ' / ${formatClock(_session.player.state.duration)}',
                style: TextStyle(color: Colors.white.withValues(alpha: .6)),
              ),
            ],
          ),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w700,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(
              deltaSeconds >= 0
                  ? Icons.fast_forward_rounded
                  : Icons.fast_rewind_rounded,
              size: 16,
              color: Colors.white.withValues(alpha: .82),
            ),
            Text(
              deltaText,
              style: TextStyle(
                color: Colors.white.withValues(alpha: .82),
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        SizedBox(
          width: 160,
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 3,
            borderRadius: BorderRadius.circular(1.5),
            color: Colors.white,
            backgroundColor: Colors.white.withValues(alpha: .25),
          ),
        ),
      ],
    );
  }

  Widget _levelBar(_Level level, double value) {
    final icon = level == _Level.brightness
        ? value < .35
              ? Icons.brightness_low_rounded
              : value < .7
              ? Icons.brightness_medium_rounded
              : Icons.brightness_high_rounded
        : value == 0
        ? Icons.volume_off_rounded
        : value < .5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Icon(icon, size: 22, color: Colors.white),
        SizedBox(
          width: 112,
          child: LinearProgressIndicator(
            value: value,
            minHeight: 4,
            borderRadius: BorderRadius.circular(2),
            color: Colors.white,
            backgroundColor: Colors.white.withValues(alpha: .25),
          ),
        ),
        SizedBox(
          width: 38,
          child: Text(
            '${(value * 100).round()}%',
            textAlign: TextAlign.right,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
