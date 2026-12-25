part of 'playback_session.dart';

typedef SubtitleFrame = ({String original, String? translation});
typedef PlaybackNotice = ({String text, Duration? undo});

String episodeSkipKey(Drama drama, Episode episode) => jsonEncode([
  drama.source,
  drama.id,
  episode.id.isEmpty ? episode.number : episode.id,
]);

extension PlaybackSessionEnhancements on PlaybackSession {
  PlaybackLoop get loopMode => store.playbackPreferences.loop;
  Duration? get loopA => _loopA;
  Duration? get loopB => _loopB;
  bool get canTuneVideo => player.platform is NativePlayer;
  bool get _mpvEnhancementRequested =>
      canTuneVideo && videoEnhancement != VideoEnhancement.off;
  double get volumeLimit =>
      canTuneVideo && store.playbackPreferences.volumeBoost ? 200 : 100;
  VideoAdjustments get videoAdjustments =>
      store.playbackPreferences.videoAdjustments;
  VideoEnhancement get videoEnhancement =>
      store.playbackPreferences.videoEnhancement;
  bool get hasExternalSubtitle => _subtitleTimeline != null;
  String? get externalSubtitleName => _externalSubtitleName;
  Duration get subtitleOffset => _subtitleOffset;
  double get subtitleScale => _subtitleScale;
  double get subtitleBottom => _subtitleBottom;
  bool get subtitleTranslationEnabled => _subtitleWindow != null;
  SubtitleTranslationError? get subtitleTranslationError =>
      _subtitleTranslationError;
  bool get autoSkip => store.playbackPreferences.autoSkip;
  SkipRule get skipRule =>
      (incognito
          ? _privateSkipRules
          : store.playbackPreferences.skipRules)[_episodeKey] ??
      const SkipRule();
  String get _episodeKey => episodeSkipKey(detail.drama, episode);
  bool get _repeatActive =>
      loopMode == PlaybackLoop.episode ||
      loopMode == PlaybackLoop.ab && _loopA != null && _loopB != null;

  Future<void> setAutoSkip(bool enabled) async {
    await _savePreferences(_preferences.copyWith(autoSkip: enabled));
    _applyTimeline(player.state.position);
  }

  Future<void> setSkipRule({
    int? introSeconds,
    int? outroSeconds,
    bool clear = false,
  }) async {
    if (!_usable || _exiting) return;
    final key = _episodeKey;
    final previous = skipRule;
    final rule = clear
        ? const SkipRule()
        : SkipRule(
            introSeconds: (introSeconds ?? previous.introSeconds).clamp(
              0,
              86400,
            ),
            outroSeconds: (outroSeconds ?? previous.outroSeconds).clamp(
              0,
              86400,
            ),
          );
    if (incognito) {
      _privateSkipRules[key] = rule;
    } else {
      await store.setEpisodeSkipRule(key, rule, source: detail.drama.source);
    }
    if (rule.introSeconds != previous.introSeconds &&
        rule.introSeconds > 0 &&
        player.state.position < Duration(seconds: rule.introSeconds)) {
      _introHandled = false;
    }
    if (rule.outroSeconds != previous.outroSeconds) {
      _outroConsumed = false;
    }
    if (autoSkip) {
      _applyTimeline(player.state.position);
    }
    _notify();
  }

  Future<void> setLoopMode(PlaybackLoop value) async {
    await _savePreferences(_preferences.copyWith(loop: value));
    if (_repeatActive) _dropQueuedNext();
    _notify();
  }

  void markLoopA() {
    if (!ready) return;
    _loopA = player.state.position;
    if (_loopB != null &&
        _loopB! < _loopA! + const Duration(milliseconds: 500)) {
      _loopB = null;
    }
    _notify();
  }

  Future<bool> markLoopB() async {
    final a = _loopA;
    final position = player.state.position;
    if (a == null ||
        !ready ||
        position < a + const Duration(milliseconds: 500)) {
      return false;
    }
    _loopB = position;
    await setLoopMode(PlaybackLoop.ab);
    return true;
  }

  void clearLoopRange() {
    _loopA = _loopB = null;
    _notify();
  }

  void undoSkipIntro() {
    final target = notice.value?.undo;
    if (target == null) return;
    notice.value = null;
    unawaited(seekTo(target));
  }

  void _showPlaybackNotice(String message, {Duration? undo}) {
    if (!_usable || _exiting) return;
    _noticeTimer?.cancel();
    notice.value = (text: message, undo: undo);
    _noticeTimer = Timer(const Duration(seconds: 5), () => notice.value = null);
  }

  void _syncEpisodeEnhancements() {
    final key = _episodeKey;
    if (key == _enhancementsEpisode) return;
    _enhancementsEpisode = key;
    _introHandled = false;
    _outroConsumed = false;
    _repeatSeek = false;
    _loopA = _loopB = null;
    notice.value = null;
    _clearExternalSubtitle();
  }

  void _applyTimeline(Duration position) {
    if (!_usable ||
        _exiting ||
        !ready ||
        _openedIndex != _index ||
        !_acceptErrors) {
      return;
    }
    if (!_playIntent ||
        !player.state.playing ||
        player.state.buffering ||
        _repeatSeek) {
      return;
    }
    final duration = player.state.duration;
    if (duration <= Duration.zero) return;
    if (!_sleepAtEpisodeEnd &&
        loopMode == PlaybackLoop.ab &&
        _loopA != null &&
        _loopB != null) {
      if (position >= _loopB!) unawaited(_repeatFrom(_loopA!));
      return;
    }
    if (!autoSkip) return;
    final rule = skipRule;
    final introEnd = Duration(seconds: rule.introSeconds);
    if (!_introHandled) {
      _introHandled = true;
      if (introEnd < duration && position < introEnd) {
        unawaited(_skipIntro(position, introEnd));
        return;
      }
    }
    final outroStart = duration - Duration(seconds: rule.outroSeconds);
    if (!_outroConsumed &&
        loopMode == PlaybackLoop.sequential &&
        hasNext &&
        !_sleepAtEpisodeEnd &&
        rule.outroSeconds > 0 &&
        outroStart > introEnd &&
        position >= outroStart &&
        position < duration) {
      _outroConsumed = true;
      unawaited(play(_index + 1));
    }
  }

  Future<void> _skipIntro(Duration from, Duration to) async {
    final generation = _generation;
    if (await seekTo(to) && _current(generation)) {
      _showPlaybackNotice(tr('已跳过片头'), undo: from);
    }
  }

  Future<void> _repeatFrom(Duration position) async {
    if (_repeatSeek) return;
    _repeatSeek = true;
    final generation = _generation;
    try {
      final moved = await seekTo(position);
      if (!_current(generation) || !_playIntent) return;
      if (!moved) {
        await play(_index, position: position.inMilliseconds / 1000);
      } else if (!player.state.playing) {
        await player.play();
      }
    } catch (_) {
      if (_current(generation)) _queueRecovery('repeat_seek');
    } finally {
      if (_current(generation)) _repeatSeek = false;
    }
  }

  Future<void> setVideoEnhancement(VideoEnhancement value) async {
    await _savePreferences(_preferences.copyWith(videoEnhancement: value));
    if (value != VideoEnhancement.off && player.platform is AndroidExoPlayer) {
      _showPlaybackNotice(tr('画质增强需切换至 mpv 内核'));
    }
    if (_mpvEnhancementRequested) _dropQueuedNext();
    _syncVideoTuning();
    _notify();
  }

  Future<void> setVideoAdjustments(VideoAdjustments value) async {
    await _savePreferences(_preferences.copyWith(videoAdjustments: value));
    final native = player.platform;
    if (native is NativePlayer) await _applyPicture(native);
    _notify();
  }

  Future<void> setVolumeBoost(bool enabled) async {
    final native = player.platform;
    if (native is! NativePlayer) return;
    await _savePreferences(_preferences.copyWith(volumeBoost: enabled));
    await native.setProperty('volume-max', enabled ? '200' : '100');
    _unmutedVolume = _unmutedVolume.clamp(1.0, volumeLimit);
    if (player.state.volume > volumeLimit) setVolume(volumeLimit);
    _notify();
  }

  Future<void> _applyPicture(NativePlayer native) async {
    final picture = videoAdjustments;
    await native.setProperty('video-rotate', '${picture.rotation}');
    await native.setProperty('brightness', '${picture.brightness}');
    await native.setProperty('contrast', '${picture.contrast}');
    await native.setProperty('saturation', '${picture.saturation}');
  }

  void _syncVideoTuning() {
    final tuning = _videoTuning;
    final supported = _visible && _usable && !_exiting && ready && !audio;
    if (!_mpvEnhancementRequested && tuning == null) return;
    (_videoTuning ??= PlaybackVideoTuning(
      (reason) => _showPlaybackNotice(switch (reason) {
        VideoTuningFallback.power => tr('省电模式：已关闭画质增强'),
        VideoTuningFallback.frames => tr('持续掉帧：已关闭画质增强'),
        VideoTuningFallback.unavailable => tr('当前视频无法启用画质增强'),
      }),
    )).update(
      player,
      videoEnhancement,
      width: supported ? _enhancementWidth : 0,
      height: supported ? _enhancementHeight : 0,
      playing: player.state.playing && !player.state.buffering,
    );
  }

  Future<bool> loadExternalSubtitle(
    String name,
    SubtitleFormat format,
    String contents,
  ) async {
    final key = _episodeKey;
    final timeline = await compute(_decodeSubtitle, (contents, format));
    if (!_usable || _exiting || key != _episodeKey || timeline.cues.isEmpty) {
      return false;
    }
    _clearExternalSubtitle();
    _subtitleTimeline = timeline;
    _externalSubtitleName = name;
    _updateSubtitles();
    _notify();
    return true;
  }

  void clearExternalSubtitle() {
    _clearExternalSubtitle();
    _notify();
  }

  void _clearExternalSubtitle() {
    _subtitleTimeline = null;
    _externalSubtitleName = null;
    _subtitleOffset = Duration.zero;
    _detachSubtitleTranslation();
    subtitleFrame.value = null;
  }

  void updateSubtitleStyle({Duration? offset, double? scale, double? bottom}) {
    if (offset != null) {
      _subtitleOffset = Duration(
        milliseconds: offset.inMilliseconds.clamp(-600000, 600000),
      );
    }
    if (scale != null) _subtitleScale = scale.clamp(.75, 2.0);
    if (bottom != null) _subtitleBottom = bottom.clamp(.04, .6);
    _updateSubtitles();
    _notify();
  }

  Future<bool> enableSubtitleTranslation(
    TranslateLanguage source,
    TranslateLanguage target, {
    bool allowCellular = false,
  }) async {
    if (!hasExternalSubtitle || !_usable) return false;
    disableSubtitleTranslation();
    final ticket = _subtitleRequest;
    final opened = await SubtitleTranslator.openDetailed(
      source,
      target,
      allowCellular: allowCellular,
    );
    final lease = opened.translator;
    if (lease == null) {
      if (_usable && !_exiting && ticket == _subtitleRequest) {
        _subtitleTranslationError = opened.error;
        _notify();
      }
      return false;
    }
    if (!_usable || _exiting || ticket != _subtitleRequest) {
      lease.release();
      return false;
    }
    _subtitleTranslationError = null;
    _subtitleLease = lease;
    _subtitleWindow = SubtitleTranslationWindow(
      lease.translate,
      _updateSubtitles,
    );
    _updateSubtitles();
    _notify();
    return true;
  }

  void disableSubtitleTranslation() {
    _detachSubtitleTranslation();
    _updateSubtitles();
    _notify();
  }

  void _detachSubtitleTranslation() {
    _subtitleRequest++;
    _subtitleTranslationError = null;
    _subtitleWindow?.dispose();
    _subtitleWindow = null;
    _subtitleLease?.release();
    _subtitleLease = null;
  }

  void _updateSubtitles() {
    final timeline = _subtitleTimeline;
    if (timeline == null || !_usable || _exiting) return;
    final position = player.state.position;
    final window = _subtitleWindow;
    if (_visible && !_docked) {
      window?.update(timeline, position, _subtitleOffset);
    }
    final active = timeline.at(position, offset: _subtitleOffset).toList();
    subtitleFrame.value = active.isEmpty
        ? null
        : (
            original: active.map((cue) => cue.text).join('\n'),
            translation: window == null
                ? null
                : active
                      .map((cue) => window.cached(cue.text))
                      .nonNulls
                      .join('\n'),
          );
  }
}

SubtitleTimeline _decodeSubtitle((String, SubtitleFormat) input) =>
    parseSubtitles(input.$1, input.$2);
