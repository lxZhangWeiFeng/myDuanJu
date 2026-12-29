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
