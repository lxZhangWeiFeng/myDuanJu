import 'dart:math' as math;

import 'danmaku_emoji.dart';
import 'danmaku_models.dart';

const danmakuMaxRows = 64;

class DanmakuFlight {
  const DanmakuFlight(
    this.item,
    this.segments,
    this.lane,
    this.width, {
    this.lifetimeMs = danmakuLifetimeMs,
  });

  final DanmakuItem item;
  final List<DanmakuSegment> segments;
  final int lane;
  final double width;
  final int lifetimeMs;

  int get endMs => item.timeMs + lifetimeMs;
  bool get scrolling => item.mode == DanmakuMode.scroll;

  double xAt(double now, double width) => scrolling
      ? width - (width + this.width) * (now - item.timeMs) / lifetimeMs
      : (width - this.width) / 2;
}

class DanmakuScheduler {
  DanmakuScheduler({
    required this.width,
    required int rows,
    int? coverageRows,
    required this.measure,
    this.lifetimeMs = danmakuLifetimeMs,
    int maxDensity = 24,
    this.showTop = true,
    this.showBottom = true,
  }) : rows = rows.clamp(0, danmakuMaxRows),
       coverageRows = (coverageRows ?? rows).clamp(
         0,
         rows.clamp(0, danmakuMaxRows),
       ),
       maxDensity = maxDensity.clamp(8, 60);

  final double width;
  final int rows, coverageRows, lifetimeMs, maxDensity;
  final bool showTop, showBottom;
  final double Function(DanmakuItem, List<DanmakuSegment>) measure;
  final flights = <DanmakuFlight>[];
  final _seen = <(String, int), int>{};

  int get maxLifetime => math.max(lifetimeMs, 4000);

  void prune(double now) {
    flights.removeWhere((flight) => flight.endMs <= now);
    _seen.removeWhere((_, end) => end <= now);
  }

  void append(Iterable<DanmakuItem> items, {double now = 0}) {
    if (!width.isFinite || width <= 0 || coverageRows == 0) return;
    for (final item in items) {
      final scrolling = item.mode == DanmakuMode.scroll;
      final duration = scrolling ? lifetimeMs : 4000;
      final end = item.timeMs + duration;
      if (end <= now ||
          item.id.isEmpty ||
          item.text.trim().isEmpty ||
          (!showTop && item.mode == DanmakuMode.top) ||
          (!showBottom && item.mode == DanmakuMode.bottom)) {
        continue;
      }
      final suffix = '#${item.count}';
      final id = item.count > 1 && item.id.endsWith(suffix)
          ? item.id.substring(0, item.id.length - suffix.length)
          : item.id;
      final key = (id, item.timeMs);
      if (_seen.containsKey(key)) continue;
      _seen[key] = end;
      final first = math.max(now, item.timeMs.toDouble());
      final overlapping = flights
          .where((flight) => flight.endMs > first && flight.item.timeMs < end)
          .toList();
      if (!_withinDensity(overlapping, first, end)) continue;
      final trimmed = truncateDanmakuSegments(
        parseDanmakuSegments(item.text),
        100,
      );
      if (trimmed.isEmpty) continue;
      final segments = item.count > 1
          ? [...trimmed, DanmakuSegment.text(' ×${item.count}')]
          : trimmed;
      final size = measure(item, segments).ceilToDouble() + 8;
      for (var index = 0; index < coverageRows; index++) {
        final lane = item.mode == DanmakuMode.bottom ? rows - 1 - index : index;
        final flight = DanmakuFlight(
          item,
          segments,
          lane,
          size,
          lifetimeMs: duration,
        );
        if (overlapping.any(
          (old) => old.lane == lane && _collides(old, flight, first),
        )) {
          continue;
        }
        final insert = _lowerFlight(item.timeMs);
        flights.insert(insert, flight);
        break;
      }
    }
  }

  bool _withinDensity(List<DanmakuFlight> overlapping, double first, int last) {
    if (overlapping.length < maxDensity) return true;
    var count = 0;
    final edges = <(int, int)>[];
    for (final flight in overlapping) {
      if (flight.item.timeMs <= first) {
        count++;
      } else {
        edges.add((flight.item.timeMs, 1));
      }
      if (flight.endMs < last) edges.add((flight.endMs, -1));
    }
    if (count >= maxDensity) return false;
    edges.sort(
      (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1),
    );
    for (final edge in edges) {
      count += edge.$2;
      if (count >= maxDensity) return false;
    }
    return true;
  }

  bool _collides(DanmakuFlight a, DanmakuFlight b, double from) {
    if (!a.scrolling || !b.scrolling) return true;
    final start = math.max(
      from,
      math.max(a.item.timeMs, b.item.timeMs).toDouble(),
    );
    final end = math.min(a.endMs, b.endMs).toDouble();
    const gap = 24;
    final beginA = a.xAt(start, width), beginB = b.xAt(start, width);
    final endA = a.xAt(end, width), endB = b.xAt(end, width);
    return !((beginA + a.width + gap <= beginB &&
            endA + a.width + gap <= endB) ||
        (beginB + b.width + gap <= beginA && endB + b.width + gap <= endA));
  }

  int _lowerFlight(int time) {
    var lo = 0, hi = flights.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (flights[mid].item.timeMs <= time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  bool hasActive(double now) {
    for (final flight in flights) {
      if (flight.item.timeMs > now) break;
      if (flight.endMs > now) return true;
    }
    return false;
  }

  double? nextStart(double now) {
    final index = _lowerFlight(now.floor());
    return index < flights.length
        ? flights[index].item.timeMs.toDouble()
        : null;
  }
}

List<DanmakuFlight> planDanmaku(
  List<DanmakuItem> items, {
  required double width,
  required int rows,
  required double Function(List<DanmakuSegment> segments) measure,
  int lifetimeMs = danmakuLifetimeMs,
  int maxDensity = 24,
  bool showTop = true,
  bool showBottom = true,
}) {
  final scheduler = DanmakuScheduler(
    width: width,
    rows: rows,
    measure: (_, segments) => measure(segments),
    lifetimeMs: lifetimeMs,
    maxDensity: maxDensity,
    showTop: showTop,
    showBottom: showBottom,
  );
  final sorted = items.where((item) => item.timeMs >= 0).toList()
    ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  scheduler.append(sorted);
  return scheduler.flights;
}
