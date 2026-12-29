import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/danmaku_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final items = List.generate(
    6000,
    (i) => DanmakuItem(id: '$i', text: '弹幕$i', timeMs: i * 500),
  );

  test('advances a bounded window without measuring the full timeline', () {
    var measured = 0;
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 10,
      measure: (_, _) {
        measured++;
        return 100;
      },
    )..append(items);
    expect(measured, 31);
    scheduler.advance(200);
    expect(measured, 31);
    for (var now = 500; now <= 3000000; now += 500) {
      scheduler.advance(now.toDouble());
      expect(scheduler.flights.length, lessThanOrEqualTo(46));
      expect(scheduler.flights.first.endMs, greaterThan(now));
      expect(
        scheduler.flights.last.item.timeMs,
        lessThanOrEqualTo(now + 15000),
      );
    }
    expect(measured, items.length);
    scheduler.advance(3010000);
    expect(scheduler.flights, isEmpty);
    expect(scheduler.nextStart(3010000), isNull);
  });

  test('seeks in either direction and wakes across gaps', () {
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 8,
      measure: (_, _) => 100,
    )..setTimeline(items, now: 0);
    for (final now in [1800000.0, 12000.0, 11500.0, 0.0]) {
      scheduler.advance(now);
      expect(scheduler.hasActive(now), isTrue);
      expect(scheduler.nextStart(now), now + 500);
      expect(scheduler.flights.every((f) => f.endMs > now), isTrue);
      expect(scheduler.flights.last.item.timeMs, now + 15000);
    }
    scheduler.setTimeline([items.last], now: 0);
    expect(scheduler.flights, isEmpty);
    final wake = scheduler.nextStart(0)!;
    expect(wake, items.last.timeMs);
    scheduler.advance(wake);
    expect(scheduler.flights.single.item, items.last);
  });

  test('mixed modes and widths do not overlap or exceed density', () {
    final scheduler =
        DanmakuScheduler(
          width: 800,
          rows: 5,
          maxDensity: 8,
          measure: (item, _) => item.timeMs % 300 == 0 ? 450 : 48,
        )..append(
          List.generate(
            5000,
            (i) => DanmakuItem(
              id: '$i',
              text: '$i',
              timeMs: i * 50,
              mode: i % 13 == 0 ? DanmakuMode.bottom : DanmakuMode.scroll,
            ),
          ),
        );
    for (var t = 0.0; t < 30000; t += 50) {
      scheduler.advance(t);
      final active = scheduler.flights
          .where((f) => f.item.timeMs <= t && f.endMs > t)
          .toList();
      expect(active.length, lessThanOrEqualTo(8));
      for (var i = 0; i < active.length; i++) {
        final a = active[i];
        for (final b in active.skip(i + 1)) {
          if (a.lane != b.lane) continue;
          expect(
            a.xAt(t, 800) + a.width + 24,
            lessThanOrEqualTo(b.xAt(t, 800) + .001),
          );
        }
      }
    }
  });

  test('data sync retains flights, lanes and measured layouts', () {
    var measured = 0;
    const first = DanmakuItem(id: 'a', text: 'first', timeMs: 1000);
    const future = DanmakuItem(id: 'b', text: 'future', timeMs: 6000);
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 3,
      measure: (_, _) {
        measured++;
        return 100;
      },
    )..setTimeline([first, future], now: 1000);
    final existing = List.of(scheduler.flights);
    const arrival = DanmakuItem(id: 'c', text: 'new', timeMs: 2100);
    scheduler.syncTimeline([first, arrival, future], now: 2000);
    expect(measured, 3);
    for (final flight in existing) {
      expect(scheduler.flights, contains(same(flight)));
      expect(
        scheduler.flights
            .singleWhere((item) => item.item.id == flight.item.id)
            .lane,
        flight.lane,
      );
    }
    expect(scheduler.flights.map((flight) => flight.item.id), ['a', 'c', 'b']);
    expect(
      scheduler.flights.singleWhere((flight) => flight.item.id == 'c').lane,
      1,
    );
    scheduler.syncTimeline([
      first.copyWith(id: 'a#3', count: 3),
      arrival,
      future,
    ], now: 2050);
    expect(measured, 3);
    expect(scheduler.flights, hasLength(3));
    expect(scheduler.flights.first, same(existing.first));
    scheduler.setTimeline([first, arrival, future], now: 1000);
    expect(scheduler.flights.first, isNot(same(existing.first)));
  });

  test('late pages respect future lane reservations and density', () {
    final reserved = List.generate(
      8,
      (index) => DanmakuItem(
        id: 'f$index',
        text: 'future',
        timeMs: 8000,
        mode: DanmakuMode.top,
      ),
    );
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 16,
      maxDensity: 8,
      measure: (_, _) => 100,
    )..setTimeline(reserved, now: 0);
    final original = List.of(scheduler.flights);
    final overlapping = List.generate(
      8,
      (index) => DanmakuItem(
        id: 'o$index',
        text: 'overlap',
        timeMs: 5000,
        mode: DanmakuMode.top,
      ),
    );
    scheduler.syncTimeline([...overlapping, ...reserved], now: 0);
    expect(scheduler.flights, orderedEquals(original));
    final early = List.generate(
      8,
      (index) => DanmakuItem(
        id: 'e$index',
        text: 'early',
        timeMs: 1000,
        mode: DanmakuMode.top,
      ),
    );
    scheduler.syncTimeline([...early, ...overlapping, ...reserved], now: 0);
    expect(scheduler.flights, hasLength(16));
    for (var time = 0.0; time < 13000; time += 100) {
      final active = scheduler.flights
          .where((flight) => flight.item.timeMs <= time && flight.endMs > time)
          .toList();
      expect(active.length, lessThanOrEqualTo(8));
      expect(
        active.map((flight) => flight.lane).toSet(),
        hasLength(active.length),
      );
    }
    scheduler.advance(1000);
    expect(scheduler.hasActive(1000), isTrue);
    scheduler.syncTimeline([...early, ...overlapping, ...reserved], now: 20000);
    expect(scheduler.flights, isEmpty);
  });

  test('simultaneous bursts stop measuring when all lanes are occupied', () {
    var measured = 0;
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 4,
      measure: (_, _) => (++measured).toDouble(),
    )..append(items.map((item) => item.copyWith(timeMs: 0)));
    expect(scheduler.flights, hasLength(4));
    expect(measured, 4);
  });
}
