import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import '../../android_exo_player.dart';
import '../../core_bridge.dart';
import '../../ios_mpv_queue_player.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';

bool _mediaKitInitialized = false;

enum PlaybackProfile { standard, channel }

String? _bundledLinuxLibmpv() {
  final libDir = path.join(path.dirname(Platform.resolvedExecutable), 'lib');
  for (final name in const ['libmpv.so', 'libmpv.so.2', 'libmpv.so.1']) {
    final candidate = path.join(libDir, name);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void ensureMediaKitInitialized() {
  if (_mediaKitInitialized) return;
  MediaKit.ensureInitialized(
    libmpv: Platform.isLinux ? _bundledLinuxLibmpv() : null,
  );
  _mediaKitInitialized = true;
}

Player createMediaKitPlayer({
  PlaybackProfile profile = PlaybackProfile.standard,
}) {
  ensureMediaKitInitialized();
  final configuration = PlayerConfiguration(
    bufferSize: (profile == PlaybackProfile.channel ? 8 : 32) * 1024 * 1024,
    logLevel: Platform.isIOS && !kReleaseMode
        ? MPVLogLevel.v
        : MPVLogLevel.error,
  );
  return Player(
    configuration: configuration,
    platformPlayer: Platform.isIOS
        ? IOSMpvQueuePlayer(configuration: configuration)
        : null,
  );
}

Player _exoPlayer({
  required bool software,
  required bool lowMemory,
  required bool channelMode,
}) {
  final configuration = const PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
      channelMode: channelMode,
    ),
  );
}

Player createAppPlayer(
  PlaybackPreferences preferences, {
  bool television = false,
  PlaybackProfile profile = PlaybackProfile.standard,
}) =>
    Platform.isAndroid &&
        preferences.androidEngine == AndroidPlayerEngine.exoplayer
    ? _exoPlayer(
        software: preferences.televisionDecoder == TelevisionDecoder.software,
        lowMemory: television,
        channelMode: profile == PlaybackProfile.channel,
      )
    : createMediaKitPlayer(profile: profile);

VideoController? createAppVideoController(
  Player player,
  PlaybackPreferences preferences,
) {
  if (player.platform is AndroidExoPlayer) return null;
  final decoder = preferences.televisionDecoder;
  final configuration =
      Platform.isAndroid && decoder == TelevisionDecoder.hardwareDirect
      ? const VideoControllerConfiguration(
          vo: 'mediacodec_embed',
          hwdec: 'mediacodec',
        )
      : VideoControllerConfiguration(
          enableHardwareAcceleration:
              decoder != TelevisionDecoder.software &&
              (!Platform.isIOS ||
                  decoder == TelevisionDecoder.optimized ||
                  decoder == TelevisionDecoder.hardwareDirect),
        );
  return VideoController(player, configuration: configuration);
}

class PlaybackHandle {
  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    bool television = false,
  }) {
    final preferences = store.playbackPreferences;
    final useExoPlayer =
        Platform.isAndroid &&
        preferences.androidEngine == AndroidPlayerEngine.exoplayer;
    final Player main;
    final Player? standby;
    if (useExoPlayer) {
      main = createAppPlayer(preferences, television: television);
      standby = null;
    } else {
      main = _mpv(preferences);
      standby = preopen && !Platform.isIOS ? _mpv(preferences) : null;
    }
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      nativeFallback: useExoPlayer ? () => _mpv(preferences) : null,
      index: index,
      position: position,
      autoplay: autoplay,
    );
  }

  PlaybackHandle.forSession(this.session);

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController? video(Player player) => _videos[player];

  Player _mpv(PlaybackPreferences preferences) {
    final player = createMediaKitPlayer();
    _videos[player] = createAppVideoController(player, preferences)!;
    return player;
  }

  void dispose() => session.dispose();
}
