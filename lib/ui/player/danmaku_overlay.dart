import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../danmaku_controller.dart';
import '../../danmaku_paint_cache.dart';
import '../../danmaku_models.dart';
import '../../danmaku_scheduler.dart';
import '../../danmaku_style.dart';
import '../../playback_preferences.dart';
import '../theme/app_breakpoints.dart';

export '../../danmaku_paint_cache.dart' show danmakuTextStyle;

class DanmakuOverlay extends StatelessWidget {
  const DanmakuOverlay({
    super.key,
    required this.controller,
    required this.video,
    this.fit = VideoFit.auto,
    this.style = const DanmakuStyle(),
    this.topLimit,
  });

  final DanmakuController controller;
  final Size? video;
  final VideoFit fit;
  final DanmakuStyle style;
  final double? topLimit;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (!constraints.hasBoundedWidth ||
              !constraints.hasBoundedHeight ||
              constraints.maxWidth <= 0 ||
              constraints.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final box = constraints.biggest;
          final shown = (video == null ? VideoFit.auto : fit).size(
            box,
            video ?? const Size(9, 16),
            MediaQuery.devicePixelRatioOf(context),
          );
          final width = math.min(box.width, shown.width);
          final videoHeight = math.min(box.height, shown.height);
          final videoTop = (box.height - videoHeight) / 2;
          final top = switch (topLimit) {
            final limit? => math.min(limit, videoTop),
            null => videoTop,
          };
          final height = videoTop + videoHeight - top;
          final fontSize =
              (AppBreakpoints.isCompact(width) ? 16.0 : 20.0) * style.scale;
          final scaler = MediaQuery.textScalerOf(context);
          final rowHeight = scaler.scale(fontSize) * 1.5;
          final rows = ((height * style.coverage.fraction - 8) / rowHeight)
              .floor()
              .clamp(0, danmakuMaxRows);
          return Align(
            alignment: Alignment.topCenter,
            child: Container(
              margin: EdgeInsets.only(top: top),
              width: width,
              height: height,
              child: ClipRect(
                child: _DanmakuLayer(
                  controller: controller,
                  width: width,
                  rows: rows,
                  rowHeight: rowHeight,
                  fontSize: fontSize,
                  style: style,
                  scaler: scaler,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _DanmakuLayer extends StatefulWidget {
  const _DanmakuLayer({
    required this.controller,
    required this.width,
    required this.rows,
    required this.rowHeight,
    required this.fontSize,
    required this.style,
    required this.scaler,
  });

  final DanmakuController controller;
  final double width;
  final int rows;
  final double rowHeight;
  final double fontSize;
  final DanmakuStyle style;
  final TextScaler scaler;

  @override
  State<_DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<_DanmakuLayer>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _clock = ValueNotifier<double>(0);
  final _imageRevision = ValueNotifier<int>(0);
  late final _repaint = Listenable.merge([_clock, _imageRevision]);
  late final DanmakuPaintCache _cache;
  Timer? _nextFlight;
  double? _scheduledStart;
  DanmakuScheduler? _scheduler;
  int _motionRevision = -1;
  int _dataRevision = -1;
  double _clockBaseMs = 0;
  double _rate = 1;
  Duration _tickerElapsed = Duration.zero;
  Object? _layout;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _cache = DanmakuPaintCache(onImageReady: _imageReady);
    widget.controller.addListener(_changed);
    _sync();
  }

  @override
  void didUpdateWidget(_DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _motionRevision = -1;
      _layout = null;
    }
    _sync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _stop();
    _ticker.dispose();
    _clock.dispose();
    _imageRevision.dispose();
    _cache.dispose();
    super.dispose();
  }

  void _imageReady() {
    if (mounted) _imageRevision.value++;
  }

  void _changed() {
    final changed = _sync();
    if (changed && mounted) setState(() {});
  }

  bool _sync() {
    final controller = widget.controller;
    var changed = false;
    if (_motionRevision != controller.motionRevision) {
      _motionRevision = controller.motionRevision;
      _clockBaseMs = controller.estimatedPositionMs;
      _rate = controller.rate;
      _tickerElapsed = Duration.zero;
      _clock.value = _clockBaseMs;
      _stopTicker();
      _nextFlight?.cancel();
      _nextFlight = null;
      _scheduledStart = null;
      changed = true;
    } else if (!_ticker.isActive && controller.moving) {
      final estimated = controller.estimatedPositionMs;
      if (estimated > _clockBaseMs) {
        _clockBaseMs = estimated;
        _clock.value = _clockBaseMs;
      }
    }
    final signature = (
      widget.width,
      widget.rows,
      widget.rowHeight,
      widget.fontSize,
      widget.scaler,
      widget.style,
      controller.layoutRevision,
    );
    if (_layout != signature) {
      _layout = signature;
      _cache.clear();
      _scheduler = _newScheduler()..setTimeline(controller.items, now: _nowMs);
      changed = true;
    } else if (_dataRevision != controller.dataRevision) {
      _scheduler?.syncTimeline(controller.items, now: _nowMs);
      changed = true;
    }
    _dataRevision = controller.dataRevision;
    if (_visible != controller.visible) {
      _visible = controller.visible;
      changed = true;
    }
    _drive();
    return changed;
  }

  DanmakuScheduler _newScheduler() => DanmakuScheduler(
    width: widget.width,
    rows: widget.rows,
    coverageRows: widget.rows,
    lifetimeMs: (danmakuLifetimeMs / widget.style.speed).round(),
    maxDensity: widget.style.maxDensity,
    showTop: widget.style.showTop,
    showBottom: widget.style.showBottom,
    measure: (item, segments) => _cache
        .painter(
          segments,
          widget.style,
          widget.scaler,
          widget.fontSize,
          color: widget.style.useSourceColor && item.color != null
              ? Color(item.color!)
              : null,
        )
        .painter
        .width,
  );

  double get _nowMs =>
      _clockBaseMs +
      (_ticker.isActive ? _tickerElapsed.inMicroseconds / 1000 * _rate : 0);

  void _tick(Duration elapsed) {
    _tickerElapsed = elapsed;
    _clock.value = _nowMs;
    _drive();
  }

  void _startTicker() {
    if (_ticker.isActive) return;
    _tickerElapsed = Duration.zero;
    _ticker.start();
  }

  void _stopTicker() {
    if (_ticker.isActive) {
      _clockBaseMs = _nowMs;
      _ticker.stop();
    }
    _tickerElapsed = Duration.zero;
  }

  void _stop() {
    _stopTicker();
    _nextFlight?.cancel();
    _nextFlight = null;
    _scheduledStart = null;
  }

  void _drive() {
    final scheduler = _scheduler;
    if (scheduler == null ||
        !_visible ||
        !widget.controller.moving ||
        widget.rows == 0) {
      _stop();
      return;
    }
    if (!_ticker.isActive) {
      final estimated = widget.controller.estimatedPositionMs;
      if (estimated > _clockBaseMs) {
        _clockBaseMs = estimated;
        _clock.value = _clockBaseMs;
      }
    }
    scheduler.advance(_nowMs);
    if (scheduler.hasActive(_nowMs)) {
      _nextFlight?.cancel();
      _nextFlight = null;
      _scheduledStart = null;
      _startTicker();
      return;
    }
    _stopTicker();
    final next = scheduler.nextStart(_clockBaseMs);
    if (next == null) {
      _nextFlight?.cancel();
      _nextFlight = null;
      _scheduledStart = null;
      return;
    }
    if (_scheduledStart == next && (_nextFlight?.isActive ?? false)) return;
    _nextFlight?.cancel();
    _scheduledStart = next;
    _nextFlight = Timer(
      Duration(
        milliseconds: math.max(1, ((next - _clockBaseMs) / _rate).ceil()),
      ),
      () {
        _nextFlight = null;
        _scheduledStart = null;
        if (!mounted || !_visible || !widget.controller.moving) return;
        _clockBaseMs = math.max(_clockBaseMs, next);
        _clock.value = _clockBaseMs;
        _drive();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible || widget.rows == 0 || _scheduler == null) {
      return const SizedBox.shrink();
    }
    final painter = _DanmakuPainter(
      scheduler: _scheduler!,
      clock: _clock,
      repaint: _repaint,
      cache: _cache,
      width: widget.width,
      rowHeight: widget.rowHeight,
      fontSize: widget.fontSize,
      style: widget.style,
      scaler: widget.scaler,
      dataRevision: widget.controller.dataRevision,
    );
    return RepaintBoundary(
      child: CustomPaint(
        painter: painter,
        size: Size(widget.width, widget.rowHeight * widget.rows),
      ),
    );
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter({
    required this.scheduler,
    required this.clock,
    required super.repaint,
    required this.cache,
    required this.width,
    required this.rowHeight,
    required this.fontSize,
    required this.style,
    required this.scaler,
    required this.dataRevision,
  });

  final DanmakuScheduler scheduler;
  final ValueListenable<double> clock;
  final DanmakuPaintCache cache;
  final double width, rowHeight, fontSize;
  final DanmakuStyle style;
  final TextScaler scaler;
  final int dataRevision;

  @override
  void paint(Canvas canvas, Size size) {
    final now = clock.value;
    for (final flight in scheduler.flights) {
      if (flight.item.timeMs > now) break;
      if (flight.endMs <= now) continue;
      final origin = Offset(
        flight.xAt(now, width),
        8 + flight.lane * rowHeight,
      );
      final paints = cache.resolve(flight, style, scaler, fontSize);
      paints.outline?.painter.paint(canvas, origin);
      paints.fill.painter.paint(canvas, origin);
      cache.paintEmojis(canvas, paints.fill, origin, style.opacity);
    }
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) =>
      oldDelegate.scheduler != scheduler ||
      oldDelegate.width != width ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.fontSize != fontSize ||
      oldDelegate.style != style ||
      oldDelegate.scaler != scaler ||
      oldDelegate.dataRevision != dataRevision;
}
