import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../danmaku_controller.dart';
import '../../danmaku_emoji.dart';
import '../../danmaku_models.dart';
import '../../danmaku_scheduler.dart';
import '../../danmaku_style.dart';
import '../../playback_preferences.dart';
import '../theme/app_breakpoints.dart';
import '../theme/app_theme.dart';

TextStyle danmakuTextStyle({
  required double fontSize,
  required DanmakuStyle style,
  bool stroke = false,
  Color? color,
}) {
  final weight = style.bold ? FontWeight.w700 : FontWeight.w500;
  final alpha = style.opacity;
  if (stroke) {
    return TextStyle(
      fontSize: fontSize,
      height: 1.2,
      fontWeight: weight,
      fontFamilyFallback: AppTheme.cjkFontFallback,
      foreground: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = style.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.black.withValues(alpha: alpha),
    );
  }
  return TextStyle(
    fontSize: fontSize,
    height: 1.2,
    fontWeight: weight,
    fontFamilyFallback: AppTheme.cjkFontFallback,
    color: (color ?? style.color).withValues(alpha: alpha),
    shadows: style.hasShadow
        ? [
            Shadow(
              color: Colors.black.withValues(alpha: .72 * alpha),
              blurRadius: style.shadow,
              offset: Offset(style.shadow * .3, style.shadow * .3),
            ),
          ]
        : null,
  );
}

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
  late final _DanmakuPaintCache _cache;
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
    _cache = _DanmakuPaintCache(onImageReady: _imageReady);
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
      _scheduler?.setTimeline(controller.items, now: _nowMs);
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
  final _DanmakuPaintCache cache;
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

class _DanmakuPaintEntry {
  _DanmakuPaintEntry(this.painter, this.assets);

  bool disposed = false;

  void dispose() {
    disposed = true;
    painter.dispose();
  }

  final TextPainter painter;
  final List<String> assets;
}

typedef _FlightPaints = ({
  _DanmakuPaintEntry fill,
  _DanmakuPaintEntry? outline,
});

class _DanmakuPaintCache {
  _DanmakuPaintCache({required this.onImageReady});

  final VoidCallback onImageReady;
  final _entries = <DanmakuPaintKey, _DanmakuPaintEntry>{};
  final _handles = Expando<_FlightPaints>();
  final _emojiPaint = Paint()..filterQuality = FilterQuality.medium;
  final _images = <String, ui.Image>{};
  final _loading = <String, Future<void>>{};
  final _failed = <String>{};
  bool _disposed = false;

  _FlightPaints resolve(
    DanmakuFlight flight,
    DanmakuStyle style,
    TextScaler scaler,
    double fontSize,
  ) {
    final old = _handles[flight];
    if (old != null && !old.fill.disposed && old.outline?.disposed != true) {
      return old;
    }
    final source = flight.item.color;
    final paints = (
      fill: painter(
        flight.segments,
        style,
        scaler,
        fontSize,
        color: style.useSourceColor && source != null ? Color(source) : null,
      ),
      outline: style.hasStroke
          ? painter(flight.segments, style, scaler, fontSize, stroke: true)
          : null,
    );
    _handles[flight] = paints;
    return paints;
  }

  _DanmakuPaintEntry painter(
    List<DanmakuSegment> segments,
    DanmakuStyle appearance,
    TextScaler scaler,
    double fontSize, {
    Color? color,
    bool stroke = false,
  }) {
    final key = appearance.paintKey(
      segments,
      fontSize: fontSize,
      scaler: scaler,
      outline: stroke,
      sourceColor: color,
    );
    final old = _entries.remove(key);
    if (old != null) {
      _entries[key] = old;
      return old;
    }
    final style = danmakuTextStyle(
      fontSize: fontSize,
      style: appearance,
      color: color,
      stroke: stroke,
    );
    final extent = danmakuEmojiExtent(fontSize: fontSize, textScaler: scaler);
    final spans = <InlineSpan>[];
    final assets = <String>[];
    for (final segment in segments) {
      if (segment.text case final text?) {
        if (text.isNotEmpty) spans.add(TextSpan(text: text, style: style));
      } else if (segment.asset case final asset?) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SizedBox(width: extent, height: extent),
          ),
        );
        assets.add(asset);
      }
    }
    final painter = TextPainter(
      text: TextSpan(style: style, children: spans),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    );
    if (assets.isNotEmpty) {
      painter.setPlaceholderDimensions([
        for (var index = 0; index < assets.length; index++)
          PlaceholderDimensions(
            size: Size(extent, extent),
            alignment: PlaceholderAlignment.middle,
          ),
      ]);
    }
    painter.layout();
    final entry = _DanmakuPaintEntry(painter, List.unmodifiable(assets));
    _entries[key] = entry;
    while (_entries.length > 240) {
      _entries.remove(_entries.keys.first)?.dispose();
    }
    return entry;
  }

  void paintEmojis(
    Canvas canvas,
    _DanmakuPaintEntry entry,
    Offset origin,
    double opacity,
  ) {
    if (entry.assets.isEmpty) return;
    final boxes = entry.painter.inlinePlaceholderBoxes;
    if (boxes == null) return;
    _emojiPaint.color = Color.fromRGBO(255, 255, 255, opacity.clamp(0.0, 1.0));
    for (
      var index = 0;
      index < math.min(boxes.length, entry.assets.length);
      index++
    ) {
      final asset = entry.assets[index];
      final image = _images[asset];
      if (image == null) {
        _load(asset);
        continue;
      }
      final destination = boxes[index].toRect().shift(origin);
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        destination,
        _emojiPaint,
      );
    }
  }

  void _load(String asset) {
    if (_disposed ||
        _failed.contains(asset) ||
        _loading.containsKey(asset) ||
        _images.containsKey(asset)) {
      return;
    }
    late final Future<void> request;
    request = _decode(asset).then((image) {
      _loading.remove(asset);
      if (image == null) {
        _failed.add(asset);
        while (_failed.length > 48) {
          _failed.remove(_failed.first);
        }
        return;
      }
      if (_disposed) {
        image.dispose();
        return;
      }
      _images[asset] = image;
      while (_images.length > 48) {
        _images.remove(_images.keys.first)?.dispose();
      }
      onImageReady();
    });
    _loading[asset] = request;
  }

  Future<ui.Image?> _decode(String asset) async {
    try {
      final data = await rootBundle.load(asset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  void clear() {
    for (final entry in _entries.values) {
      entry.dispose();
    }
    _entries.clear();
  }

  void dispose() {
    _disposed = true;
    clear();
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _loading.clear();
  }
}
