import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../components/cine_pressable.dart';
import '../downloads/download_actions.dart';
import '../downloads/download_picker_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import '../widgets/contained_slider.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import 'cast_page.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_chrome.dart';
import 'player_home_button.dart';
import 'player_input.dart';
import 'player_progress.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'portrait_player_page.dart';

const _seekStep = Duration(seconds: 10);

class AudioPlayerPage extends StatefulWidget {
  const AudioPlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onMiniWindow;

  @override
  State<AudioPlayerPage> createState() => _AudioPlayerPageState();
}

class _AudioPlayerPageState extends State<AudioPlayerPage>
    with WidgetsBindingObserver {
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.audio,
    seekStep: _seekStep.inSeconds,
  );
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Player? _bound;
  int? _boundGeneration;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  Timer? _seekTimer;

  PlaybackSession get _session => widget.handle.session;

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _bind();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _seekTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    if (_boundGeneration != _session.videoGeneration) {
      _boundGeneration = _session.videoGeneration;
      _dragging = false;
      _endSeek();
    }
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
          _refresh();
        }
      }),
    );
    for (final changes in [
      stream.duration,
      stream.buffering,
      stream.playing,
      stream.volume,
    ]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  void _changed() {
    _bind();
    _refresh();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openSettings() => showPlayerSheet(
    context,
    (_) => PlaybackSettings(
      session: _session,
      onFailure: _saveFailed,
      onMiniWindow: widget.onMiniWindow,
    ),
  );

  Future<void> _openEpisodes() => showPlayerSheet(
    context,
    (_) => EpisodeSheet(
      session: _session,
      onSeasons: () => unawaited(_openSeasons()),
      canDownload: _canDownload,
      onDownload: (detail, episodes) {
        if (mounted) {
          unawaited(downloadEpisodes(context, widget.store, detail, episodes));
        }
      },
    ),
  );

  Future<void> _openSeasons({bool reopenEpisodes = true}) async {
    DramaSeason? picked;
    await showPlayerSheet(
      context,
      fitContent: true,
      (_) =>
          SeasonSheet(session: _session, onSeason: (season) => picked = season),
    );
    if (!mounted) return;
    if (picked case final season?) {
      await _switchSeason(season);
    } else if (reopenEpisodes) {
      await _openEpisodes();
    }
  }

  Future<void> _switchSeason(DramaSeason season) async {
    if (_session.switchingSeason ||
        season.drama.id == _session.detail.drama.id) {
      return;
    }
    if (!await _session.playSeason(season) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('{0}切换失败，请稍后重试', [season.label]))),
      );
    }
  }

  Future<void> _openSpeed() => _choices(
    title: tr('倍速'),
    choices: [
      for (final speed in playbackSpeeds)
        (
          label: '${speed}x',
          selected: speed == _session.speed,
          apply: () => _change(() => _session.setSpeed(speed)),
        ),
    ],
  );

  Future<void> _openSleep() => _choices(
    title: sleepTimerLabel(_session),
    choices: [
      for (final choice in sleepChoices)
        (
          label: choice.label,
          selected: choice.selected(_session),
          apply: () => choice.apply(_session),
        ),
    ],
  );

  Future<void> _choices({
    required String title,
    required List<({String label, bool selected, VoidCallback apply})> choices,
  }) {
    return showPlayerSheet(
      context,
      (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PlayerHeader(title: title, onClose: () => Navigator.pop(context)),
          Expanded(
            child: PlayerChoices<int>(
              values: List.generate(choices.length, (index) => index),
              selected: choices.indexWhere((choice) => choice.selected),
              label: (index) => choices[index].label,
              onSelected: (index) {
                Navigator.pop(context);
                choices[index].apply();
              },
            ),
          ),
        ],
      ),
    );
  }

  void _openDownloads() => openPage<void>(
    context,
    (_) => DownloadPickerPage(store: widget.store, detail: _session.detail),
  );

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: Theme(
        data: playerTheme(context),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: DesktopPlayerShortcuts(
            controller: _inputs,
            child: PlayerPointerRegion(
              controller: _inputs,
              wheel: false,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CoverBackdrop(
                    drama: _session.detail.drama,
                    sigma: 48,
                    opacity: 1,
                    overlay: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x880B0D12),
                        Color(0xAB0B0D12),
                        Color(0xF40B0D12),
                      ],
                      stops: [0, .45, .84],
                    ),
                  ),
                  _layout(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _layout() => SafeArea(
    child: LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 820;
        final inset = wide ? 20.0 : 12.0;
        final session = _session;
        final drama = session.detail.drama;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayoutWidth.wideGrid,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 6, inset, wide ? 16 : 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  PlayerGlass(
                    radius: playerPillRadius,
                    child: Row(
                      spacing: 4,
                      children: [
                        PlayerAction(
                          icon: Icons.keyboard_arrow_down_rounded,
                          label: tr('返回'),
                          glass: false,
                          onPressed: () =>
                              unawaited(Navigator.maybePop(context)),
                        ),
                        if (PlayerHomeButton.available(context))
                          const PlayerHomeButton(glass: false),
                        Expanded(
                          child: Text(
                            SourceSite.byId(drama.source).name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: playerStatusStyle,
                          ),
                        ),
                        if (widget.onMiniWindow case final mini?)
                          PlayerAction(
                            icon: Icons.picture_in_picture_alt_rounded,
                            label: tr('小窗播放'),
                            glass: false,
                            onPressed: mini,
                          ),
                      ],
                    ),
                  ),
                  if (session.saveWarning case final warning?)
                    PlayerSaveWarning(
                      message: warning,
                      retry: session.saveProgress,
                    ),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [
                        Expanded(child: _stage(wide: wide)),
                        if (wide)
                          SizedBox(
                            width: (box.maxWidth * .35).clamp(288.0, 400.0),
                            child: _playlist(),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _stage({required bool wide}) => LayoutBuilder(
    builder: (context, box) {
      final session = _session;
      final drama = session.detail.drama;
      final error = session.error;
      final design = AppDesign.of(context);
      final artHeight = (box.maxHeight - (isTouchPlatform(context) ? 310 : 368))
          .clamp(144.0, wide ? 360.0 : 320.0);
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
            child: Column(
              spacing: 16,
              children: [
                PlayerPointerRegion(
                  controller: _inputs,
                  child: error != null
                      ? SizedBox(
                          height: math.max(200.0, artHeight),
                          child: PlayerFailure(
                            session: session,
                            error: error,
                            backgroundColor: Colors.transparent,
                          ),
                        )
                      : SizedBox(
                          height: artHeight,
                          child: AspectRatio(
                            aspectRatio: 3 / 4,
                            child: PlayerGlass(
                              padding: const EdgeInsets.all(1),
                              child: DramaCover(
                                drama: drama,
                                radius: CineRadius.radiusLG,
                                details: false,
                              ),
                            ),
                          ),
                        ),
                ),
                PlayerGlass(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    spacing: 10,
                    children: [
                      Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 4,
                              children: [
                                Semantics(
                                  header: true,
                                  child: Text(
                                    session.episode.label,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: design.pageTitle.copyWith(
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                Text(
                                  drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: design.meta.copyWith(
                                    color: playerMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PlayerFollowAction(
                            store: widget.store,
                            drama: drama,
                            glass: false,
                          ),
                        ],
                      ),
                      PlaybackProgressBuilder(
                        player: session.player,
                        builder: _progress,
                      ),
                      _transport(context),
                      if (!isTouchPlatform(context)) _volumeBar(),
                    ],
                  ),
                ),
                _toolDock(wide: wide),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _transport(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primaryFixedDim;
    final session = _session;
    final busy = session.loading || session.ready && session.stalled;
    return Column(
      spacing: 4,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 12,
          children: [
            PlayerAction(
              icon: Icons.skip_previous_rounded,
              label: tr('上一集'),
              iconSize: 22,
              onPressed: session.hasPrevious
                  ? () => unawaited(session.previous())
                  : null,
            ),
            CinePressable(
              semanticLabel: session.paused ? tr('播放') : tr('暂停'),
              onTap: busy ? null : session.togglePlayback,
              borderRadius: BorderRadius.circular(32),
              focusColor: accent,
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: accent.withValues(alpha: .34)),
                  gradient: RadialGradient(
                    colors: [
                      accent,
                      accent,
                      const Color(0xFF12151D),
                      const Color(0xFF353844),
                      const Color(0xFF12151D),
                    ],
                    stops: const [0, .67, .71, .83, 1],
                  ),
                ),
                child: Center(
                  child: busy
                      ? const SizedBox.square(
                          dimension: 22,
                          child: CircularProgressIndicator(
                            color: Colors.black,
                            strokeWidth: 2,
                          ),
                        )
                      : Icon(
                          session.paused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          color: Colors.black,
                          size: 30,
                        ),
                ),
              ),
            ),
            PlayerAction(
              icon: Icons.skip_next_rounded,
              label: tr('下一集'),
              iconSize: 22,
              onPressed: session.hasNext
                  ? () => unawaited(session.next())
                  : null,
            ),
          ],
        ),
        if (busy && !session.local)
          NetworkSpeedText(session: session, style: playerStatusStyle),
      ],
    );
  }

  Widget _toolDock({required bool wide}) {
    final session = _session;
    final sleeping = session.sleepAtEpisodeEnd || session.sleepAt != null;
    return PlayerGlass(
      padding: const EdgeInsets.all(4),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 4,
        runSpacing: 4,
        children: [
          PlayerAction(
            label: tr('倍速'),
            text: '${session.speed}x',
            glass: false,
            onPressed: session.ready ? _openSpeed : null,
          ),
          if (!wide)
            PlayerAction(
              icon: Icons.queue_music_rounded,
              label: tr('选集'),
              glass: false,
              onPressed: _openEpisodes,
            ),
          PlayerAction(
            icon: sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
            label: sleepTimerLabel(session),
            selected: sleeping,
            glass: false,
            onPressed: _openSleep,
          ),
          if (_canDownload)
            PlayerAction(
              icon: Icons.download_rounded,
              label: tr('下载选集'),
              glass: false,
              onPressed: _openDownloads,
            ),
          if (castSupported)
            PlayerAction(
              icon: Icons.cast_rounded,
              label: tr('投屏'),
              glass: false,
              onPressed: () => unawaited(startCast(context, session)),
            ),
          PlayerAction(
            icon: Icons.settings_rounded,
            label: tr('播放设置'),
            glass: false,
            onPressed: _openSettings,
          ),
        ],
      ),
    );
  }

  Widget _playlist() {
    final session = _session;
    final episodes = session.detail.episodes;
    return PlayerGlass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PlayerHeader(
            title: tr('选集'),
            subtitle: '${session.index + 1} / ${episodes.length}',
            actions: [
              if (session.detail.seasons.isNotEmpty)
                PlayerAction(
                  icon: Icons.layers_rounded,
                  label: tr('选择季'),
                  glass: false,
                  onPressed: () => _openSeasons(reopenEpisodes: false),
                ),
            ],
          ),
          Expanded(
            child: EpisodeGrid(
              episodes: episodes,
              current: session.index,
              selecting: false,
              selected: const {},
              touch: isTouchPlatform(context),
              cineGlass: true,
              inset: 12,
              onSelectionChanged: () {},
              onPick: (index) {
                if (index != session.index) unawaited(session.play(index));
              },
            ),
          ),
        ],
      ),
    );
  }

  String get _status {
    if (_session.loading) return _session.loadingMessage;
    if (_session.ready && _session.stalled) {
      return tr('正在缓冲');
    }
    if (_session.sleepAtEpisodeEnd || _session.sleepAt != null) {
      return sleepTimerLabel(_session);
    }
    return '';
  }

  Widget _progress(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final status = _status;
    return Column(
      children: [
        PlayerProgress(
          elapsed: formatClock(Duration(milliseconds: position.round())),
          total: formatClock(duration),
          dragging: _dragging,
          slider: Slider(
            key: ValueKey(session.videoGeneration),
            value: position,
            max: max,
            secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
              0.0,
              max,
            ),
            semanticFormatterCallback: (value) =>
                formatClock(Duration(milliseconds: value.round())),
            onChangeStart: seekable
                ? (value) {
                    _seekTimer?.cancel();
                    _seekTarget = null;
                    unawaited(
                      HapticFeedback.selectionClick().catchError((Object _) {}),
                    );
                    setState(() {
                      _dragging = true;
                      _seekValue = value;
                    });
                  }
                : null,
            onChanged: seekable
                ? (value) => setState(() => _seekValue = value)
                : null,
            onChangeEnd: (value) {
              _dragging = false;
              if (seekable) {
                _seekTarget = value;
                _seekTimer?.cancel();
                _seekTimer = Timer(const Duration(seconds: 2), () {
                  if (mounted) setState(_endSeek);
                });
                unawaited(
                  session.seekTo(Duration(milliseconds: value.round())),
                );
                setState(() {});
              } else {
                setState(_endSeek);
              }
            },
          ),
        ),
        if (status.isNotEmpty)
          Text(
            status,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppDesign.of(context).meta.copyWith(color: playerMuted),
          ),
      ],
    );
  }

  Widget _volumeBar() {
    final volume = _session.player.state.volume.clamp(
      0.0,
      _session.volumeLimit,
    );
    final icon = volume == 0
        ? Icons.volume_off_rounded
        : volume < 50
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;
    return Row(
      spacing: 8,
      children: [
        PlayerAction(
          icon: icon,
          label: volume == 0 ? tr('取消静音') : tr('静音'),
          glass: false,
          onPressed: _session.toggleMute,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              padding: EdgeInsets.zero,
              activeTrackColor: Colors.white.withValues(alpha: .85),
              thumbColor: Colors.white,
              inactiveTrackColor: Colors.white.withValues(alpha: .2),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: SliderComponentShape.noOverlay,
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: ContainedSlider(
              slider: Slider(
                value: volume,
                max: _session.volumeLimit,
                semanticFormatterCallback: (value) =>
                    tr('音量 {0}%', [value.round()]),
                onChanged: _session.setVolume,
              ),
            ),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            '${volume.round()}%',
            textAlign: TextAlign.right,
            style: AppDesign.of(
              context,
            ).meta.copyWith(color: Colors.white.withValues(alpha: .6)),
          ),
        ),
      ],
    );
  }
}
