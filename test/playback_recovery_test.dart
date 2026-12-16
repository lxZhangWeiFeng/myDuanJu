import 'package:duanju_app/playback_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('startup and playback stalls use independent deadlines', () {
    final health = PlaybackHealth();
    final startedAt = DateTime.utc(2027);

    expect(
      health.stalled(
        position: Duration.zero,
        playing: true,
        foreground: true,
        now: startedAt,
        startup: true,
      ),
      isFalse,
    );
    expect(
      health.stalled(
        position: Duration.zero,
        playing: true,
        foreground: true,
        now: startedAt.add(const Duration(seconds: 7)),
        startup: true,
      ),
      isFalse,
    );
    expect(
      health.stalled(
        position: Duration.zero,
        playing: true,
        foreground: true,
        now: startedAt.add(const Duration(seconds: 8)),
        startup: true,
      ),
      isTrue,
    );

    health.reset();
    expect(
      health.stalled(
        position: const Duration(seconds: 10),
        playing: true,
        foreground: true,
        now: startedAt,
        startup: true,
      ),
      isFalse,
    );
    expect(
      health.stalled(
        position: const Duration(seconds: 10),
        playing: true,
        foreground: true,
        now: startedAt.add(const Duration(seconds: 1)),
      ),
      isFalse,
    );
    expect(
      health.stalled(
        position: const Duration(seconds: 10),
        playing: true,
        foreground: true,
        now: startedAt.add(const Duration(seconds: 20)),
      ),
      isFalse,
    );
    expect(
      health.stalled(
        position: const Duration(seconds: 10),
        playing: true,
        foreground: true,
        now: startedAt.add(const Duration(seconds: 21)),
      ),
      isTrue,
    );
  });
}
