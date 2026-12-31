import 'dart:ui';

import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tapToPause defaults off and old or invalid JSON remains off', () {
    expect(const PlaybackPreferences().tapToPause, isFalse);
    for (final value in <Map<String, dynamic>>[
      {},
      {'tapToPause': null},
      {'tapToPause': 'true'},
      {'tapToPause': 1},
    ]) {
      expect(PlaybackPreferences.fromJson(value).tapToPause, isFalse);
    }
  });

  test('tapToPause round trips both values and copyWith preserves it', () {
    for (final enabled in [false, true]) {
      final preferences = PlaybackPreferences(tapToPause: enabled);
      expect(preferences.toJson()['tapToPause'], enabled);
      final restored = PlaybackPreferences.fromJson(preferences.toJson());
      expect(restored.tapToPause, enabled);
      expect(restored.toJson(), preferences.toJson());
      expect(preferences.copyWith(speed: 1.5).tapToPause, enabled);
      expect(preferences.copyWith(tapToPause: !enabled).tapToPause, !enabled);
    }
  });

  test('playback enhancements default off for old or unknown values', () {
    final preferences = PlaybackPreferences.fromJson({
      'videoEnhancement': 'unknown',
      'loop': 'unknown',
    });
    expect(preferences.autoSkip, isFalse);
    expect(preferences.skipRules, isEmpty);
    expect(preferences.videoEnhancement, VideoEnhancement.off);
    expect(preferences.loop, PlaybackLoop.sequential);
    expect(preferences.volumeBoost, isFalse);
  });

  test('skip rules, picture, gain and each loop mode round-trip', () {
    for (final mode in PlaybackLoop.values) {
      for (final enhancement in VideoEnhancement.values) {
        final settings = PlaybackPreferences(
          autoSkip: true,
          skipRules: const {
            'episode': SkipRule(introSeconds: 90, outroSeconds: 36),
          },
          videoEnhancement: enhancement,
          videoAdjustments: const VideoAdjustments(
            rotation: 90,
            mirror: true,
            saturation: -10,
          ),
          volumeBoost: true,
          loop: mode,
        );
        final restored = PlaybackPreferences.fromJson(settings.toJson());
        expect(restored.toJson(), settings.toJson());
        expect(restored.skipRules['episode']?.introSeconds, 90);
        expect(restored.skipRules['episode']?.outroSeconds, 36);
      }
    }
  });

  test('bad skip timings cannot break the playback preference slice', () {
    final settings = PlaybackPreferences.fromJson({
      'speed': 1.5,
      'skipRules': {
        'valid': {'introSeconds': -1, 'outroSeconds': 999999},
        'invalid': 42,
      },
    });
    expect(settings.speed, 1.5);
    expect(settings.skipRules.keys, ['valid']);
    expect(settings.skipRules['valid']?.introSeconds, 0);
    expect(settings.skipRules['valid']?.outroSeconds, 86400);
  });

  test('old payloads fall back to the danmaku defaults', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 1.5,
      'quality': 720,
    });
    expect(preferences.speed, 1.5);
    expect(preferences.quality, 720);
    expect(preferences.danmakuScale, 1);
    expect(preferences.danmakuOpacity, 1);
    expect(preferences.danmakuBold, isTrue);
    expect(preferences.danmakuStroke, 0);
    expect(preferences.danmakuShadow, 3);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuSpeed, 1);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuWords, isEmpty);
    expect(preferences.danmakuDensity, 24);
    expect(preferences.danmakuSourceColor, isTrue);
    expect(preferences.danmakuTopEnabled, isTrue);
    expect(preferences.danmakuBottomEnabled, isTrue);
    expect(preferences.danmakuSmartMerge, isTrue);
    expect(preferences.danmakuBlockedRegexes, isEmpty);
    expect(preferences.danmakuServerUrl, isEmpty);
  });

  test('danmaku values round trip through json', () {
    const preferences = PlaybackPreferences(
      danmakuScale: 1.4,
      danmakuColor: 0xFFFFE066,
      danmakuOpacity: .6,
      danmakuBold: false,
      danmakuStroke: 2,
      danmakuShadow: 6,
      danmakuCoverage: DanmakuCoverage.full,
      danmakuSpeed: 1.5,
      danmakuMerge: DanmakuMerge.thirty,
      danmakuWords: ['剧透', '广告'],
      danmakuDensity: 48,
      danmakuSourceColor: false,
      danmakuTopEnabled: false,
      danmakuBottomEnabled: true,
      danmakuSmartMerge: false,
      danmakuBlockedRegexes: [r'剧透\\d', '广告'],
      danmakuServerUrl: 'https://danmaku.example.test/api/v2',
    );
    final restored = PlaybackPreferences.fromJson(preferences.toJson());
    expect(restored.toJson(), preferences.toJson());
    expect(restored.danmakuColor, 0xFFFFE066);
    expect(restored.danmakuCoverage, DanmakuCoverage.full);
    expect(restored.danmakuMerge, DanmakuMerge.thirty);
    expect(restored.danmakuWords, ['剧透', '广告']);
    expect(restored.danmakuDensity, 48);
    expect(restored.danmakuSourceColor, isFalse);
    expect(restored.danmakuTopEnabled, isFalse);
    expect(restored.danmakuBottomEnabled, isTrue);
    expect(restored.danmakuSmartMerge, isFalse);
    expect(restored.danmakuBlockedRegexes, [r'剧透\\d', '广告']);
    expect(restored.danmakuServerUrl, 'https://danmaku.example.test/api/v2');
  });

  test('new danmaku options reject invalid values and clamp density', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'danmakuDensity': 999,
      'danmakuBlockedRegexes': ['[', r'(a)\1', 'valid.*'],
      'danmakuServerUrl': 'file:///tmp/danmaku',
    });
    expect(preferences.danmakuDensity, 60);
    expect(preferences.danmakuBlockedRegexes, ['valid.*']);
    expect(preferences.danmakuServerUrl, isEmpty);
    expect(
      PlaybackPreferences.fromJson(const {'danmakuDensity': 1}).danmakuDensity,
      8,
    );
  });

  test('out of range danmaku values are clamped', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'danmakuScale': 9,
      'danmakuOpacity': 0,
      'danmakuStroke': -4,
      'danmakuShadow': 99,
      'danmakuSpeed': 9,
      'danmakuCoverage': 'unknown',
      'danmakuMerge': 'weekly',
      'danmakuColor': 0xFF123456,
    });
    expect(preferences.danmakuScale, danmakuScaleMax);
    expect(preferences.danmakuOpacity, .1);
    expect(preferences.danmakuStroke, danmakuStrokeMin);
    expect(preferences.danmakuShadow, danmakuShadowMax);
    expect(preferences.danmakuSpeed, danmakuSpeedMax);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuColor, 0xFFFFFFFF);
  });

  test('blocked words are trimmed, deduplicated and capped', () {
    expect(normalizeDanmakuWords(null), isEmpty);
    expect(normalizeDanmakuWords('剧透'), isEmpty);
    expect(normalizeDanmakuWords(const [' 剧透 ', '', '剧透', 12]), ['剧透']);
    expect(normalizeDanmakuWords(const ['SB', 'ｓｂ', '!!']), ['SB']);

    final many = [for (var i = 0; i < danmakuWordLimit + 5; i++) 'w$i'];
    expect(normalizeDanmakuWords(many), hasLength(danmakuWordLimit));

    final long = 'a' * (danmakuWordLength + 1);
    expect(normalizeDanmakuWords([long]), isEmpty);
  });

  test('invalid speed still rejects the payload', () {
    expect(
      () => PlaybackPreferences.fromJson(const {'speed': 1.3}),
      throwsFormatException,
    );
  });

  test('video fit defaults to auto and round trips through json', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).videoFit,
      VideoFit.auto,
    );
    expect(
      PlaybackPreferences.fromJson(const {'videoFit': 'unknown'}).videoFit,
      VideoFit.auto,
    );
    const preferences = PlaybackPreferences(videoFit: VideoFit.ratio4x3);
    expect(
      PlaybackPreferences.fromJson(preferences.toJson()).videoFit,
      VideoFit.ratio4x3,
    );
  });

  test('video fit sizes a 16:9 video inside a 400x400 box', () {
    const box = Size(400, 400);
    const video = Size(1920, 1080);
    Size size(VideoFit fit) => fit.size(box, video, 2);
    expect(size(VideoFit.auto), const Size(400, 225));
    expect(size(VideoFit.stretch), box);
    expect(size(VideoFit.crop).width, closeTo(711.1, .1));
    expect(size(VideoFit.crop).height, 400);
    expect(size(VideoFit.fitWidth), const Size(400, 225));
    expect(size(VideoFit.fitHeight).width, closeTo(711.1, .1));
    expect(size(VideoFit.original), const Size(960, 540));
    expect(size(VideoFit.ratio4x3), const Size(400, 300));
    expect(size(VideoFit.ratio16x9), const Size(400, 225));
  });

  test('video fit sizes a 9:16 video on a tall phone screen', () {
    const box = Size(360, 800);
    const video = Size(1080, 1920);
    Size size(VideoFit fit) => fit.size(box, video, 3);
    expect(size(VideoFit.auto), const Size(360, 640));
    expect(size(VideoFit.crop), const Size(450, 800));
    expect(size(VideoFit.fitWidth), const Size(360, 640));
    expect(size(VideoFit.fitHeight), const Size(450, 800));
    expect(size(VideoFit.original), const Size(360, 640));
    expect(size(VideoFit.ratio4x3), const Size(360, 480));
    expect(size(VideoFit.ratio16x9), const Size(360, 640));
  });

  test('android player engine defaults to exoplayer and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    expect(
      PlaybackPreferences.fromJson(const {
        'androidEngine': 'unknown',
      }).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    const mpv = PlaybackPreferences(androidEngine: AndroidPlayerEngine.mpv);
    expect(
      PlaybackPreferences.fromJson(mpv.toJson()).androidEngine,
      AndroidPlayerEngine.mpv,
    );
  });

  test('keepPlayingOnExit defaults to false and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).keepPlayingOnExit,
      isFalse,
    );
    const enabled = PlaybackPreferences(keepPlayingOnExit: true);
    expect(
      PlaybackPreferences.fromJson(enabled.toJson()).keepPlayingOnExit,
      isTrue,
    );
  });
}
