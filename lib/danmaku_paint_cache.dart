import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'danmaku_emoji.dart';
import 'danmaku_scheduler.dart';
import 'danmaku_style.dart';
import 'ui/theme/app_theme.dart';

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

class DanmakuPaintEntry {
  DanmakuPaintEntry(this.key, this.painter, this.assets);

  final DanmakuPaintKey key;

  bool disposed = false;

  void dispose() {
    disposed = true;
    painter.dispose();
  }

  final TextPainter painter;
  final List<String> assets;
}

typedef DanmakuFlightPaints = ({
  DanmakuPaintEntry fill,
  DanmakuPaintEntry? outline,
});

class DanmakuPaintCache {
  DanmakuPaintCache({required this.onImageReady});

  final VoidCallback onImageReady;

  @visibleForTesting
  List<String> get cachedImageAssets => List.unmodifiable(_images.keys);
  final _entries = <DanmakuPaintKey, DanmakuPaintEntry>{};
  final _handles = Expando<DanmakuFlightPaints>();
  final _emojiPaint = Paint()..filterQuality = FilterQuality.medium;
  final _images = <String, ui.Image>{};
  final _loading = <String, Future<void>>{};
  final _failed = <String>{};
  bool _disposed = false;

  DanmakuFlightPaints resolve(
    DanmakuFlight flight,
    DanmakuStyle style,
    TextScaler scaler,
    double fontSize,
  ) {
    final old = _handles[flight];
    if (old != null && !old.fill.disposed && old.outline?.disposed != true) {
      _touch(old.fill);
      if (old.outline case final outline?) _touch(outline);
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

  void _touch(DanmakuPaintEntry entry) {
    _entries.remove(entry.key);
    _entries[entry.key] = entry;
  }

  DanmakuPaintEntry painter(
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
    final entry = DanmakuPaintEntry(key, painter, List.unmodifiable(assets));
    _entries[key] = entry;
    while (_entries.length > 240) {
      _entries.remove(_entries.keys.first)?.dispose();
    }
    return entry;
  }

  void paintEmojis(
    Canvas canvas,
    DanmakuPaintEntry entry,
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
      final image = _images.remove(asset);
      if (image == null) {
        _load(asset);
        continue;
      }
      _images[asset] = image;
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
