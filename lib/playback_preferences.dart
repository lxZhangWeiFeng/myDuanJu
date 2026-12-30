import 'dart:math' as math;
import 'dart:ui' show Size;

import 'app_language.dart';
import 'catalog_sort.dart';
import 'danmaku_filters.dart';
import 'desktop_player_bindings.dart';

const playbackSpeeds = [.5, .75, 1.0, 1.1, 1.25, 1.5, 2.0, 3.0];
const boostSpeeds = [1.5, 2.0, 2.5, 3.0, 4.0];
const danmakuColors = [
  0xFFFFFFFF,
  0xFFFFE066,
  0xFF66E0FF,
  0xFFFF8FB8,
  0xFF8CF08C,
];

class SkipRule {
  const SkipRule({this.introSeconds = 0, this.outroSeconds = 0});

  final int introSeconds;
  final int outroSeconds;
  bool get isEmpty => introSeconds == 0 && outroSeconds == 0;

  Map<String, Object> toJson() => {
    'introSeconds': introSeconds,
    'outroSeconds': outroSeconds,
  };

  factory SkipRule.fromJson(Map value) => SkipRule(
    introSeconds: _boundedInt(value['introSeconds'], 0, 86400),
    outroSeconds: _boundedInt(value['outroSeconds'], 0, 86400),
  );
}

int _boundedInt(Object? value, int min, int max) =>
    value is int ? value.clamp(min, max) : 0;

Map<String, SkipRule> _skipRules(Object? value) {
  if (value is! Map) return const {};
  return Map.unmodifiable({
    for (final entry in value.entries)
      if (entry.key is String && entry.value is Map)
        entry.key as String: SkipRule.fromJson(entry.value as Map),
  });
}

enum VideoEnhancement { off, sharpen, fast, standard }

enum PlaybackLoop { sequential, episode, ab }

class VideoAdjustments {
  const VideoAdjustments({
    this.rotation = 0,
    this.mirror = false,
    this.brightness = 0,
    this.contrast = 0,
    this.saturation = 0,
  });

  final int rotation;
  final bool mirror;
  final int brightness;
  final int contrast;
  final int saturation;

  VideoAdjustments copyWith({
    int? rotation,
    bool? mirror,
    int? brightness,
    int? contrast,
    int? saturation,
  }) => VideoAdjustments(
    rotation: rotation ?? this.rotation,
    mirror: mirror ?? this.mirror,
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
  );

  Map<String, Object> toJson() => {
    'rotation': rotation,
    'mirror': mirror,
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
  };

  factory VideoAdjustments.fromJson(Object? value) {
    if (value is! Map) return const VideoAdjustments();
    return VideoAdjustments(
      rotation: _boundedInt(value['rotation'], 0, 270) ~/ 90 * 90,
      mirror: value['mirror'] == true,
      brightness: _boundedInt(value['brightness'], -100, 100),
      contrast: _boundedInt(value['contrast'], -100, 100),
      saturation: _boundedInt(value['saturation'], -100, 100),
    );
  }
}

enum AndroidPlayerEngine { exoplayer, mpv }

enum TelevisionDecoder { optimized, hardware, software, hardwareDirect }

enum DanmakuCoverage {
  quarter(.25, '顶部四分之一'),
  half(.5, '顶部一半'),
  full(1, '全部');

  const DanmakuCoverage(this.fraction, this._label);

  final double fraction;
  final String _label;
  String get label => tr(_label);
}

enum DanmakuMerge {
  off(0, '关闭'),
  ten(10, '10 秒'),
  twenty(20, '20 秒'),
  thirty(30, '30 秒');

  const DanmakuMerge(this.seconds, this._label);

  final int seconds;
  final String _label;
  String get label => tr(_label);
}

enum VideoFit {
  auto('自动'),
  stretch('拉伸'),
  crop('裁切'),
  fitWidth('等宽'),
  fitHeight('等高'),
  original('原始'),
  ratio4x3('4:3'),
  ratio16x9('16:9');

  const VideoFit(this._label);

  final String _label;
  String get label => tr(_label);

  Size size(Size box, Size video, double pixelRatio) {
    final aspect = video.width / video.height;
    double long(double ratio) => aspect < 1 ? 1 / ratio : ratio;
    Size fit(double aspect, double Function(double, double) pick) {
      final height = pick(box.height, box.width / aspect);
      return Size(height * aspect, height);
    }

    return switch (this) {
      auto => fit(aspect, math.min),
      stretch => box,
      crop => fit(aspect, math.max),
      fitWidth => Size(box.width, box.width / aspect),
      fitHeight => Size(box.height * aspect, box.height),
      original => video / pixelRatio,
      ratio4x3 => fit(long(4 / 3), math.min),
      ratio16x9 => fit(long(16 / 9), math.min),
    };
  }
}

const danmakuScaleMin = .6;
const danmakuScaleMax = 2.0;

const danmakuStrokeMin = 0.0;
const danmakuStrokeMax = 6.0;

const danmakuShadowMin = 0.0;
const danmakuShadowMax = 12.0;

const danmakuSpeedMin = .5;
const danmakuSpeedMax = 2.0;

const danmakuWordLength = 40;
const danmakuWordLimit = 60;

class PlaybackPreferences {
  const PlaybackPreferences({
    this.speed = 1,
    this.boostSpeed = 2,
    this.quality = 0,
    this.autoAdvance = true,
    this.danmaku = true,
    this.danmakuScale = 1,
    this.danmakuColor = 0xFFFFFFFF,
    this.danmakuOpacity = 1,
    this.danmakuBold = true,
    this.danmakuStroke = 0,
    this.danmakuShadow = 3,
    this.danmakuCoverage = DanmakuCoverage.half,
    this.danmakuSpeed = 1,
    this.danmakuMerge = DanmakuMerge.ten,
    this.danmakuWords = const [],
    this.danmakuDensity = 24,
    this.danmakuSourceColor = true,
    this.danmakuTopEnabled = true,
    this.danmakuBottomEnabled = true,
    this.danmakuSmartMerge = true,
    this.danmakuBlockedRegexes = const [],
    this.danmakuServerUrl = '',
    this.preload = true,
    this.androidEngine = AndroidPlayerEngine.exoplayer,
    this.televisionDecoder = TelevisionDecoder.optimized,
    this.preopen,
    this.doubleTapSeek = true,
    this.tapToPause = false,
    this.swipeLevels = true,
    this.swipeEpisodes = false,
    this.progressLine = true,
    this.showClock = true,
    this.showNetworkSpeed = true,
    this.autoHideControls = true,
    this.hideSystemBars = true,
    this.portraitStyleForWide = false,
    this.directPlay = false,
    this.autoPictureInPicture = false,
    this.backgroundPlayback = false,
    this.keepPlayingOnExit = false,
    this.videoFit = VideoFit.auto,
    this.desktopBindings = const DesktopPlayerBindings(),
    this.autoSkip = false,
    this.skipRules = const {},
    this.videoEnhancement = VideoEnhancement.off,
    this.videoAdjustments = const VideoAdjustments(),
    this.volumeBoost = false,
    this.loop = PlaybackLoop.sequential,
  });

  final double speed;
  final int quality;
  final bool autoAdvance;
  final bool danmaku;
  final double danmakuScale;
  final int danmakuColor;
  final double danmakuOpacity;
  final bool danmakuBold;
  final double danmakuStroke;
  final double danmakuShadow;
  final DanmakuCoverage danmakuCoverage;
  final double danmakuSpeed;
  final DanmakuMerge danmakuMerge;
  final double boostSpeed;

  String get boostLabel =>
      tr('{0} 倍速', [boostSpeed % 1 == 0 ? boostSpeed.toInt() : boostSpeed]);
  final List<String> danmakuWords;
  final int danmakuDensity;
  final bool danmakuSourceColor;
  final bool danmakuTopEnabled;
  final bool danmakuBottomEnabled;
  final bool danmakuSmartMerge;
  final List<String> danmakuBlockedRegexes;
  final String danmakuServerUrl;
  final bool preload;
  final AndroidPlayerEngine androidEngine;
  final TelevisionDecoder televisionDecoder;
  final bool? preopen;
  final bool doubleTapSeek;
  final bool tapToPause;
  final bool swipeLevels;
  final bool swipeEpisodes;
  final bool progressLine;
  final bool showClock;
  final bool showNetworkSpeed;
  final bool autoHideControls;
  final bool hideSystemBars;
  final bool portraitStyleForWide;
  final bool directPlay;
  final bool autoPictureInPicture;
  final bool backgroundPlayback;
  final bool keepPlayingOnExit;
  final VideoFit videoFit;
  final DesktopPlayerBindings desktopBindings;
  final bool autoSkip;
  final Map<String, SkipRule> skipRules;
  final VideoEnhancement videoEnhancement;
  final VideoAdjustments videoAdjustments;
  final bool volumeBoost;
  final PlaybackLoop loop;

  bool preopens({required bool television}) => preopen ?? !television;

  PlaybackPreferences copyWith({
    double? speed,
    int? quality,
    bool? autoAdvance,
    bool? danmaku,
    double? danmakuScale,
    int? danmakuColor,
    double? danmakuOpacity,
    bool? danmakuBold,
    double? danmakuStroke,
    double? danmakuShadow,
    DanmakuCoverage? danmakuCoverage,
    double? danmakuSpeed,
    DanmakuMerge? danmakuMerge,
    double? boostSpeed,
    List<String>? danmakuWords,
    int? danmakuDensity,
    bool? danmakuSourceColor,
    bool? danmakuTopEnabled,
    bool? danmakuBottomEnabled,
    bool? danmakuSmartMerge,
    List<String>? danmakuBlockedRegexes,
    String? danmakuServerUrl,
    bool? preload,
    AndroidPlayerEngine? androidEngine,
    TelevisionDecoder? televisionDecoder,
    bool? preopen,
    bool? doubleTapSeek,
    bool? tapToPause,
    bool? swipeLevels,
    bool? swipeEpisodes,
    bool? progressLine,
    bool? showClock,
    bool? showNetworkSpeed,
    bool? autoHideControls,
    bool? hideSystemBars,
    bool? portraitStyleForWide,
    bool? directPlay,
    bool? autoPictureInPicture,
    bool? backgroundPlayback,
    bool? keepPlayingOnExit,
    VideoFit? videoFit,
    DesktopPlayerBindings? desktopBindings,
    bool? autoSkip,
    Map<String, SkipRule>? skipRules,
    VideoEnhancement? videoEnhancement,
    VideoAdjustments? videoAdjustments,
    bool? volumeBoost,
    PlaybackLoop? loop,
  }) => PlaybackPreferences(
    speed: speed ?? this.speed,
    quality: quality ?? this.quality,
    autoAdvance: autoAdvance ?? this.autoAdvance,
    danmaku: danmaku ?? this.danmaku,
    danmakuScale: danmakuScale ?? this.danmakuScale,
    danmakuColor: danmakuColor ?? this.danmakuColor,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuBold: danmakuBold ?? this.danmakuBold,
    danmakuStroke: danmakuStroke ?? this.danmakuStroke,
    danmakuShadow: danmakuShadow ?? this.danmakuShadow,
    danmakuCoverage: danmakuCoverage ?? this.danmakuCoverage,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuMerge: danmakuMerge ?? this.danmakuMerge,
    boostSpeed: boostSpeed ?? this.boostSpeed,
    danmakuWords: danmakuWords ?? this.danmakuWords,
    danmakuDensity: danmakuDensity?.clamp(8, 60) ?? this.danmakuDensity,
    danmakuSourceColor: danmakuSourceColor ?? this.danmakuSourceColor,
    danmakuTopEnabled: danmakuTopEnabled ?? this.danmakuTopEnabled,
    danmakuBottomEnabled: danmakuBottomEnabled ?? this.danmakuBottomEnabled,
    danmakuSmartMerge: danmakuSmartMerge ?? this.danmakuSmartMerge,
    danmakuBlockedRegexes: danmakuBlockedRegexes == null
        ? this.danmakuBlockedRegexes
        : normalizeDanmakuRegexes(danmakuBlockedRegexes),
    danmakuServerUrl: danmakuServerUrl == null
        ? this.danmakuServerUrl
        : normalizeDanmakuServerUrl(danmakuServerUrl) ?? '',
    preload: preload ?? this.preload,
    androidEngine: androidEngine ?? this.androidEngine,
    televisionDecoder: televisionDecoder ?? this.televisionDecoder,
    preopen: preopen ?? this.preopen,
    doubleTapSeek: doubleTapSeek ?? this.doubleTapSeek,
    tapToPause: tapToPause ?? this.tapToPause,
    swipeLevels: swipeLevels ?? this.swipeLevels,
    swipeEpisodes: swipeEpisodes ?? this.swipeEpisodes,
    progressLine: progressLine ?? this.progressLine,
    showClock: showClock ?? this.showClock,
    showNetworkSpeed: showNetworkSpeed ?? this.showNetworkSpeed,
    autoHideControls: autoHideControls ?? this.autoHideControls,
    hideSystemBars: hideSystemBars ?? this.hideSystemBars,
    portraitStyleForWide: portraitStyleForWide ?? this.portraitStyleForWide,
    directPlay: directPlay ?? this.directPlay,
    autoPictureInPicture: autoPictureInPicture ?? this.autoPictureInPicture,
    backgroundPlayback: backgroundPlayback ?? this.backgroundPlayback,
    keepPlayingOnExit: keepPlayingOnExit ?? this.keepPlayingOnExit,
    videoFit: videoFit ?? this.videoFit,
    desktopBindings: desktopBindings ?? this.desktopBindings,
    autoSkip: autoSkip ?? this.autoSkip,
    skipRules: skipRules ?? this.skipRules,
    videoEnhancement: videoEnhancement ?? this.videoEnhancement,
    videoAdjustments: videoAdjustments ?? this.videoAdjustments,
    volumeBoost: volumeBoost ?? this.volumeBoost,
    loop: loop ?? this.loop,
  );

  Map<String, dynamic> toJson() => {
    'speed': speed,
    'quality': quality,
    'autoAdvance': autoAdvance,
    'danmaku': danmaku,
    'danmakuScale': danmakuScale,
    'danmakuColor': danmakuColor,
    'danmakuOpacity': danmakuOpacity,
    'danmakuBold': danmakuBold,
    'danmakuStroke': danmakuStroke,
    'danmakuShadow': danmakuShadow,
    'danmakuCoverage': danmakuCoverage.name,
    'danmakuSpeed': danmakuSpeed,
    'danmakuMerge': danmakuMerge.name,
    'boostSpeed': boostSpeed,
    'danmakuWords': danmakuWords,
    'danmakuDensity': danmakuDensity.clamp(8, 60),
    'danmakuSourceColor': danmakuSourceColor,
    'danmakuTopEnabled': danmakuTopEnabled,
    'danmakuBottomEnabled': danmakuBottomEnabled,
    'danmakuSmartMerge': danmakuSmartMerge,
    'danmakuBlockedRegexes': danmakuBlockedRegexes,
    'danmakuServerUrl': danmakuServerUrl,
    'preload': preload,
    if (androidEngine != AndroidPlayerEngine.exoplayer)
      'androidEngine': androidEngine.name,
    'televisionDecoder': televisionDecoder.name,
    if (preopen != null) 'preopen': preopen,
    'doubleTapSeek': doubleTapSeek,
    'tapToPause': tapToPause,
    'swipeLevels': swipeLevels,
    'swipeEpisodes': swipeEpisodes,
    'progressLine': progressLine,
    'showClock': showClock,
    'showNetworkSpeed': showNetworkSpeed,
    'autoHideControls': autoHideControls,
    'hideSystemBars': hideSystemBars,
    'portraitStyleForWide': portraitStyleForWide,
    'directPlay': directPlay,
    'autoPictureInPicture': autoPictureInPicture,
    'backgroundPlayback': backgroundPlayback,
    if (keepPlayingOnExit) 'keepPlayingOnExit': keepPlayingOnExit,
    'videoFit': videoFit.name,
    if (!desktopBindings.isDefault) 'desktopBindings': desktopBindings.toJson(),
    if (autoSkip) 'autoSkip': true,
    if (skipRules.isNotEmpty)
      'skipRules': skipRules.map((key, rule) => MapEntry(key, rule.toJson())),
    'videoEnhancement': videoEnhancement.name,
    'videoAdjustments': videoAdjustments.toJson(),
    if (volumeBoost) 'volumeBoost': true,
    'loop': loop.name,
  };

  factory PlaybackPreferences.fromJson(Map<String, dynamic> value) {
    final speed = (value['speed'] as num? ?? 1).toDouble();
    final quality = value['quality'] as int? ?? 0;
    final boostSpeed = (value['boostSpeed'] as num? ?? 2).toDouble();
    final autoAdvance = value['autoAdvance'] as bool? ?? true;
    final danmaku = value['danmaku'] as bool? ?? true;
    final preload = value['preload'] as bool? ?? true;
    final danmakuScale = (value['danmakuScale'] as num? ?? 1).toDouble();
    final danmakuColor = value['danmakuColor'] as int? ?? 0xFFFFFFFF;
    if (!playbackSpeeds.contains(speed) || quality < 0 || quality > 4320) {
      throw FormatException(tr('播放偏好无效'));
    }
    return PlaybackPreferences(
      speed: speed,
      boostSpeed: boostSpeeds.contains(boostSpeed) ? boostSpeed : 2,
      quality: quality,
      autoAdvance: autoAdvance,
      danmaku: danmaku,
      danmakuScale: danmakuScale.clamp(danmakuScaleMin, danmakuScaleMax),
      danmakuColor: danmakuColors.contains(danmakuColor)
          ? danmakuColor
          : 0xFFFFFFFF,
      danmakuOpacity: (value['danmakuOpacity'] as num? ?? 1).toDouble().clamp(
        0.1,
        1.0,
      ),
      danmakuBold: value['danmakuBold'] as bool? ?? true,
      danmakuStroke: (value['danmakuStroke'] as num? ?? 0).toDouble().clamp(
        danmakuStrokeMin,
        danmakuStrokeMax,
      ),
      danmakuShadow: (value['danmakuShadow'] as num? ?? 3).toDouble().clamp(
        danmakuShadowMin,
        danmakuShadowMax,
      ),
      danmakuCoverage:
          DanmakuCoverage.values.asNameMap()[value['danmakuCoverage']] ??
          DanmakuCoverage.half,
      danmakuSpeed: (value['danmakuSpeed'] as num? ?? 1).toDouble().clamp(
        danmakuSpeedMin,
        danmakuSpeedMax,
      ),
      danmakuMerge:
          DanmakuMerge.values.asNameMap()[value['danmakuMerge']] ??
          DanmakuMerge.ten,
      danmakuWords: normalizeDanmakuWords(value['danmakuWords']),
      danmakuDensity: switch (value['danmakuDensity']) {
        final int n => n.clamp(8, 60),
        _ => 24,
      },
      danmakuSourceColor: value['danmakuSourceColor'] != false,
      danmakuTopEnabled: value['danmakuTopEnabled'] != false,
      danmakuBottomEnabled: value['danmakuBottomEnabled'] != false,
      danmakuSmartMerge: value['danmakuSmartMerge'] != false,
      danmakuBlockedRegexes: normalizeDanmakuRegexes(
        value['danmakuBlockedRegexes'],
      ),
      danmakuServerUrl:
          normalizeDanmakuServerUrl(value['danmakuServerUrl']) ?? '',
      preload: preload,
      androidEngine:
          AndroidPlayerEngine.values.asNameMap()[value['androidEngine']] ??
          AndroidPlayerEngine.exoplayer,
      televisionDecoder:
          TelevisionDecoder.values.asNameMap()[value['televisionDecoder']] ??
          TelevisionDecoder.optimized,
      preopen: value['preopen'] as bool?,
      doubleTapSeek: value['doubleTapSeek'] as bool? ?? true,
      tapToPause: value['tapToPause'] == true,
      swipeLevels: value['swipeLevels'] as bool? ?? true,
      swipeEpisodes: value['swipeEpisodes'] as bool? ?? false,
      progressLine: value['progressLine'] as bool? ?? true,
      showClock: value['showClock'] as bool? ?? true,
      showNetworkSpeed: value['showNetworkSpeed'] as bool? ?? true,
      autoHideControls: value['autoHideControls'] as bool? ?? true,
      hideSystemBars: value['hideSystemBars'] as bool? ?? true,
      portraitStyleForWide: value['portraitStyleForWide'] as bool? ?? false,
      directPlay: value['directPlay'] as bool? ?? false,
      autoPictureInPicture: value['autoPictureInPicture'] as bool? ?? false,
      backgroundPlayback: value['backgroundPlayback'] as bool? ?? false,
      keepPlayingOnExit: value['keepPlayingOnExit'] as bool? ?? false,
      videoFit: VideoFit.values.asNameMap()[value['videoFit']] ?? VideoFit.auto,
      desktopBindings: DesktopPlayerBindings.fromJson(value['desktopBindings']),
      autoSkip: value['autoSkip'] == true,
      skipRules: _skipRules(value['skipRules']),
      videoEnhancement:
          VideoEnhancement.values.asNameMap()[value['videoEnhancement']] ??
          VideoEnhancement.off,
      videoAdjustments: VideoAdjustments.fromJson(value['videoAdjustments']),
      volumeBoost: value['volumeBoost'] == true,
      loop:
          PlaybackLoop.values.asNameMap()[value['loop']] ??
          PlaybackLoop.sequential,
    );
  }
}

List<String> normalizeDanmakuWords(Object? value) {
  if (value is! List) return const [];
  final words = <String>[];
  final keys = <String>{};
  for (final entry in value) {
    if (entry is! String) continue;
    final word = entry.trim();
    if (word.length > danmakuWordLength) continue;
    final key = normalizedSearchText(word);
    if (key.isEmpty || !keys.add(key)) continue;
    words.add(word);
    if (words.length >= danmakuWordLimit) break;
  }
  return List.unmodifiable(words);
}
