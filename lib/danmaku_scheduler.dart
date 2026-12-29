import 'dart:collection';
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
  static const _lookAheadMs = 15000;
  late final _lanes = List<DanmakuFlight?>.filled(rows, null);
  final _scrollEnds = Queue<int>();
  final _fixedEnds = Queue<int>();
  final _handled = <(int, String)>{};
  List<DanmakuItem> _items = const [];
  int _cursor = 0;
  double? _lastAdvance;

  int get maxLifetime => math.max(lifetimeMs, 4000);

  void prune(double now) {
    flights.removeWhere((flight) => flight.endMs <= now);
  }

  void append(Iterable<DanmakuItem> items, {double now = 0}) {
    final sorted = [..._items, ...items]
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    syncTimeline(sorted, now: now);
  }

  void syncTimeline(List<DanmakuItem> sorted, {required double now}) {
    final previous = _lastAdvance;
    if (previous == null || now < previous || now > previous + _lookAheadMs) {
      setTimeline(sorted, now: now);
      return;
    }
    _items = sorted;
    prune(now);
    _handled.removeWhere((key) => key.$1 <= now - maxLifetime);
    _cursor = _lowerItem(now - maxLifetime);
    _schedule(now, now + _lookAheadMs, incremental: true);
    flights.sort((a, b) => a.item.timeMs.compareTo(b.item.timeMs));
    final scrollEnds = <int>[];
    final fixedEnds = <int>[];
    for (final flight in flights) {
      (flight.scrolling ? scrollEnds : fixedEnds).add(flight.endMs);
    }
    _scrollEnds
      ..clear()
      ..addAll(scrollEnds..sort());
    _fixedEnds
      ..clear()
      ..addAll(fixedEnds..sort());
    _lastAdvance = now;
  }

  int _lowerItem(double time) {
    var lo = 0, hi = _items.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_items[mid].timeMs <= time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void setTimeline(List<DanmakuItem> sorted, {required double now}) {
    _items = sorted;
    _lastAdvance = null;
    advance(now);
  }

  void advance(double now) {
    if (!width.isFinite || width <= 0 || coverageRows == 0) return;
    final previous = _lastAdvance;
    if (previous == null || now < previous || now > previous + _lookAheadMs) {
      flights.clear();
      _lanes.fillRange(0, rows, null);
      _scrollEnds.clear();
      _fixedEnds.clear();
      _handled.clear();
      _cursor = _lowerItem(now - maxLifetime);
    } else if (now - previous < 250) {
      return;
    } else {
      prune(now);
      _handled.removeWhere((key) => key.$1 <= now - maxLifetime);
    }
    _lastAdvance = now;
    _schedule(now, now + _lookAheadMs);
  }

  void _schedule(double now, double until, {bool incremental = false}) {
    int? time;
    final seen = <String>{};
    while (_cursor < _items.length && _items[_cursor].timeMs <= until) {
      final item = _items[_cursor++];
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
      if (!_handled.add((item.timeMs, id))) continue;
      final first = math.max(now, item.timeMs.toDouble());
      if (time != item.timeMs) {
        time = item.timeMs;
        seen.clear();
        while (_scrollEnds.isNotEmpty && _scrollEnds.first <= first) {
          _scrollEnds.removeFirst();
        }
        while (_fixedEnds.isNotEmpty && _fixedEnds.first <= first) {
          _fixedEnds.removeFirst();
        }
      }
      if ((!incremental &&
              _scrollEnds.length + _fixedEnds.length >= maxDensity) ||
          (incremental && !_densityAvailable(first, end)) ||
          seen.contains(id)) {
        continue;
      }
      bool available(int lane) {
        if (incremental) return true;
        final last = _lanes[lane];
        return last == null ||
            last.endMs <= first ||
            (scrolling &&
                last.scrolling &&
                last.xAt(first, width) + last.width + 24 <= width);
      }

      int laneAt(int index) =>
          item.mode == DanmakuMode.bottom ? rows - 1 - index : index;
      var index = 0;
      while (index < coverageRows && !available(laneAt(index))) {
        index++;
      }
      if (index == coverageRows) continue;
      final trimmed = truncateDanmakuSegments(
        parseDanmakuSegments(item.text),
        100,
      );
      if (trimmed.isEmpty) continue;
      final segments = item.count > 1
          ? [...trimmed, DanmakuSegment.text(' ×${item.count}')]
          : trimmed;
      final size = measure(item, segments).ceilToDouble() + 8;
      for (; index < coverageRows; index++) {
        final lane = laneAt(index);
        final last = _lanes[lane];
        final flight = DanmakuFlight(
          item,
          segments,
          lane,
          size,
          lifetimeMs: duration,
        );
        if (incremental
            ? flights.any(
                (other) => other.lane == lane && _overlaps(other, flight, now),
              )
            : last != null &&
                  last.endMs > first &&
                  _collides(last, flight, first)) {
          continue;
        }
        seen.add(id);
        if (last == null || last.item.timeMs <= item.timeMs) {
          _lanes[lane] = flight;
        }
        (scrolling ? _scrollEnds : _fixedEnds).addLast(end);
        flights.add(flight);
        break;
      }
    }
  }

  bool _densityAvailable(double start, int end) {
    var count = 0;
    final events = <(int, int)>[];
    for (final flight in flights) {
      if (flight.endMs <= start || flight.item.timeMs >= end) continue;
      if (flight.item.timeMs <= start) {
        count++;
      } else {
        events.add((flight.item.timeMs, 1));
      }
      events.add((flight.endMs, -1));
    }
    if (count >= maxDensity) return false;
    events.sort((a, b) {
      final time = a.$1.compareTo(b.$1);
      return time != 0 ? time : a.$2.compareTo(b.$2);
    });
    for (final event in events) {
      count += event.$2;
      if (count >= maxDensity) return false;
    }
    return true;
  }

  bool _overlaps(DanmakuFlight a, DanmakuFlight b, double now) {
    final (earlier, later) = a.item.timeMs <= b.item.timeMs ? (a, b) : (b, a);
    final start = math.max(now, later.item.timeMs.toDouble());
    if (earlier.endMs <= start || later.endMs <= start) return false;
    return _collides(earlier, later, start);
  }

  bool _collides(DanmakuFlight last, DanmakuFlight next, double start) {
    if (!last.scrolling || !next.scrolling) return true;
    final end = last.endMs.toDouble();
    final gap = last.width + 24;
    return last.xAt(start, width) + gap > next.xAt(start, width) ||
        last.xAt(end, width) + gap > next.xAt(end, width);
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
    if (index < flights.length) return flights[index].item.timeMs.toDouble();
    return _cursor < _items.length ? _items[_cursor].timeMs.toDouble() : null;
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
  if (width.isFinite && width > 0 && scheduler.coverageRows > 0) {
    scheduler._items = sorted;
    scheduler._schedule(0, double.infinity);
  }
  return scheduler.flights;
}
