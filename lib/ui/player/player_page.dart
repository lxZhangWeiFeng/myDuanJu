import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../desktop_player_bindings.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../android/components/cine_cards.dart';
import '../android/player/android_player_chrome.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/android_design.dart';
import '../theme/app_theme.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_surface.dart';
import 'portrait_player_page.dart' show EpisodeSheet, SeasonSheet;
import 'player_input.dart';
import 'window_fullscreen.dart';

const _panelWidth = 360.0;

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.padFullscreen,
    this.onWindowFullscreen,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final ValueNotifier<bool>? padFullscreen;
  final ValueChanged<bool>? onWindowFullscreen;
  final VoidCallback? onMiniWindow;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  final _focus = FocusNode(debugLabel: 'player');
  final _surfaceKey = GlobalKey();
  final _hint = ValueNotifier('');
  final _selected = <int>{};
  Timer? _hintTimer;
  late bool _wide = !_touch && widget.store.playerWide;
  bool _windowFullscreen = false;
  LogicalKeyboardKey? _seekKey;
  int? _seekEpisode;
  late final _inputs = PlayerInputController(
    session: () => _playback,
    scope: PlayerInputScope.video,
    onFullscreen: () => unawaited(_toggleFullscreen()),
    onHint: _say,
  );
  bool _selecting = false;

  PlaybackSession get _playback => widget.handle.session;
  Drama get _drama => _playback.detail.drama;
  List<Episode> get _episodes => _playback.detail.episodes;
  bool get _touch => widget.padFullscreen != null;
  bool get _fullscreen => widget.padFullscreen?.value ?? _windowFullscreen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _cancelSeekBoost();
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _hint.dispose();
    _focus.dispose();
    if (_windowFullscreen) {
      widget.onWindowFullscreen?.call(false);
      unawaited(_setFullScreen(false));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _playback.setForeground(playerVisible(state));
    if (state != AppLifecycleState.resumed) _cancelSeekBoost();
  }

  void _cancelSeekBoost() {
    if (_seekKey == null) return;
    _seekKey = null;
    _seekEpisode = null;
    _playback.endBoost();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _roomy => MediaQuery.sizeOf(context).width - 32 >= 840;

  Future<void> _setFullScreen(bool value) => setWindowFullScreen(value);

  Future<void> _toggleFullscreen() async {
    if (_playback.locked) return _say(tr('已锁定，点屏幕显示锁图标'));
    if (widget.padFullscreen case final pad?) {
      pad.value = !pad.value;
      _focus.requestFocus();
      return;
    }
    final next = !_windowFullscreen;
    widget.onWindowFullscreen?.call(next);
    setState(() => _windowFullscreen = next);
    _focus.requestFocus();
    await _setFullScreen(next);
  }

  void _toggleWide() {
    setState(() => _wide = !_wide);
    _focus.requestFocus();
    unawaited(widget.store.setPlayerWide(_wide).catchError((Object _) {}));
  }

  bool get _filled => _fullscreen || _wide && !_selecting;

  void _back() {
    if (_playback.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
    } else if (_fullscreen) {
      unawaited(_toggleFullscreen());
    } else if (_selecting) {
      _endSelection();
    } else if (_wide) {
      _toggleWide();
    } else {
      unawaited(Navigator.maybePop(context));
    }
  }

  void _startSelection() {
    setState(() {
      _selecting = true;
      _selected.clear();
    });
    _focus.requestFocus();
  }

  void _endSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    _focus.requestFocus();
  }

  void _download() {
    final episodes = [
      for (final index in _selected.toList()..sort()) _episodes[index],
    ];
    _endSelection();
    unawaited(
      downloadEpisodes(context, widget.store, _playback.detail, episodes),
    );
  }

  Future<void> _openTabletEpisodes() => showPlayerSheet(
    context,
    (_) => EpisodeSheet(
      session: _playback,
      onSeasons: () => unawaited(_openTabletSeasons()),
      canDownload: _canDownload,
      onDownload: (indexes) => unawaited(
        downloadEpisodes(context, widget.store, _playback.detail, [
          for (final index in indexes) _episodes[index],
        ]),
      ),
    ),
  );

  Future<void> _openTabletSeasons() async {
    DramaSeason? selected;
    await showPlayerSheet(
      context,
      fitContent: true,
      (_) => SeasonSheet(
        session: _playback,
        onSeason: (season) => selected = season,
      ),
    );
    if (!mounted) return;
    if (selected case final season?) {
      if (!_playback.switchingSeason &&
          !await _playback.playSeason(season) &&
          mounted) {
        _say(tr('{0}切换失败，请稍后重试', [season.label]));
      }
    } else {
      await _openTabletEpisodes();
    }
  }

  void _say(String text) {
    _hintTimer?.cancel();
    _hint.value = text;
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      _hint.value = '';
    });
  }

  void _seek(int seconds) {
    final target = _playback.seekBy(seconds);
    if (target == null) return;
    _say(
      seconds > 0
          ? tr('快进至 {0}', [formatClock(target)])
          : tr('后退至 {0}', [formatClock(target)]),
    );
  }

  void _volume(double volume) =>
      _say(volume == 0 ? tr('已静音') : tr('音量 {0}%', [volume.round()]));

  void _episode(int direction) {
    final target = _playback.index + direction;
    if (target < 0) return _say(tr('已经是第一集'));
    if (target >= _episodes.length) return _say(tr('已经是最后一集'));
    unawaited(direction == 1 ? _playback.next() : _playback.previous());
    _say(tr('第 {0} 集', [_episodes[target].number]));
  }

  bool _key(KeyEvent event) {
    if (!mounted) return false;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    if (key == _seekKey && event is KeyUpEvent) {
      _seekKey = null;
      final sameEpisode = _seekEpisode == _playback.index;
      _seekEpisode = null;
      if (!_playback.endBoost() && sameEpisode) _seek(5);
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) _back();
      PlayerKeyClaim.claim(event);
      return true;
    }
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.video);
    if (_playback.locked) {
      if (action == PlayerInputAction.fullscreen) {
        if (down) unawaited(_toggleFullscreen());
        PlayerKeyClaim.claim(event);
        return true;
      }
      return false;
    }
    switch (action) {
      case PlayerInputAction.fullscreen:
        if (down) unawaited(_toggleFullscreen());
      case PlayerInputAction.playPause:
        if (down) _playback.togglePlayback();
      case PlayerInputAction.seekForward:
        if (down) {
          _seekKey = key;
          _seekEpisode = _playback.index;
          _playback.beginBoost();
        }
      case PlayerInputAction.seekBackward:
        if (down) _seek(-5);
      case PlayerInputAction.volumeUp:
        if (repeat) _volume(_playback.changeVolume(5));
      case PlayerInputAction.volumeDown:
        if (repeat) _volume(_playback.changeVolume(-5));
      case PlayerInputAction.mute:
        if (down) _volume(_playback.toggleMute());
      case PlayerInputAction.nextEpisode:
        if (down) _episode(1);
      case PlayerInputAction.previousEpisode:
        if (down) _episode(-1);
      default:
        return false;
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cine = isAndroidPadUi(context);
    final panel = _roomy && (!_wide || _selecting);
    final dark = cine
        ? androidPlayerTheme(context)
        : theme.brightness == Brightness.dark
        ? theme
        : AppTheme.build(
            theme.colorScheme.primary,
            Brightness.dark,
            television: false,
          );
    final surface = Theme(
      data: dark,
      child: ClipRRect(
        key: _surfaceKey,
        borderRadius: _filled
            ? BorderRadius.zero
            : cine
            ? playerPanelRadius
            : BorderRadius.circular(16),
        child: ColoredBox(
          color: Colors.black,
          child: PlayerSurface(
            handle: widget.handle,
            hint: _hint,
            touch: _touch,
            fullscreen: _fullscreen,
            wide: _wide,
            onFullscreen: () => unawaited(_toggleFullscreen()),
            onWide: _toggleWide,
            onWheel: (event) => _inputs.wheel(event, context),
            onPointerDown: (event) => _inputs.pointerDown(event, context),
            onMiniWindow: widget.onMiniWindow,
            onEpisodes: cine && (_filled || !panel)
                ? _openTabletEpisodes
                : null,
            onSurface: _focus.requestFocus,
            onSay: _say,
          ),
        ),
      ),
    );
    return PopScope(
      canPop: !_playback.locked && !_fullscreen && !_selecting && !_wide,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          backgroundColor: _filled ? Colors.black : theme.colorScheme.surface,
          body: _filled
              ? SafeArea(child: surface)
              : SafeArea(
                  child: ListenableBuilder(
                    listenable: _playback,
                    builder: (context, _) => Column(
                      children: [
                        cine ? _androidHeader(dark, panel: panel) : _header(),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: surface),
                                if (panel) ...[
                                  const SizedBox(width: 16),
                                  SizedBox(
                                    width: _panelWidth,
                                    child: cine
                                        ? _androidPanel(dark)
                                        : _panel(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _androidHeader(ThemeData dark, {required bool panel}) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    child: Theme(
      data: dark,
      child: AndroidPlayerGlass(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          spacing: 6,
          children: [
            AndroidPlayerAction(
              icon: Icons.arrow_back_rounded,
              label: tr('返回'),
              glass: false,
              onPressed: _back,
            ),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  '${_drama.title} · ${_playback.episode.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AndroidDesign.of(
                    context,
                  ).sectionTitle.copyWith(color: Colors.white),
                ),
              ),
            ),
            AndroidPlayerFollowAction(
              store: widget.store,
              drama: _drama,
              onToggled: _focus.requestFocus,
              glass: false,
            ),
            if (!_selecting && _canDownload && panel)
              AndroidPlayerAction(
                icon: Icons.download_rounded,
                label: tr('下载选集'),
                glass: false,
                onPressed: _startSelection,
              ),
          ],
        ),
      ),
    ),
  );

  Widget _androidPanel(ThemeData dark) {
    final all = _selected.length == _episodes.length;
    return CineGroupedCard(
      padding: EdgeInsets.zero,
      borderRadius: playerPanelRadius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: CineSectionHeader(
              title: _selecting ? tr('下载选集') : tr('选集'),
              count: _episodes.length,
            ),
          ),
          Expanded(child: _episodeList(cine: true)),
          if (_selecting)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Theme(
                data: dark,
                child: AndroidPlayerBatchBar(
                  count: _selected.length,
                  all: all,
                  onCancel: _endSelection,
                  onToggleAll: () => setState(() {
                    all
                        ? _selected.clear()
                        : _selected.addAll(
                            List.generate(_episodes.length, (i) => i),
                          );
                  }),
                  onDownload: _selected.isEmpty ? null : _download,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _header() {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 64,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 16, 0),
        child: Row(
          spacing: 8,
          children: [
            IconButton(
              onPressed: _back,
              icon: const Icon(Icons.arrow_back_rounded),
              style: IconButton.styleFrom(fixedSize: const Size.square(44)),
            ),
            Expanded(
              child: Text(
                '${_drama.title} · ${_playback.episode.label}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_selecting) ...[
              Text(
                tr('已选 {0} 集', [_selected.length]),
                style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
              ),
              TextButton(onPressed: _endSelection, child: Text(tr('取消'))),
              TextButton(
                onPressed: () => setState(() {
                  _selected.length == _episodes.length
                      ? _selected.clear()
                      : _selected.addAll(
                          List.generate(_episodes.length, (index) => index),
                        );
                }),
                child: Text(
                  _selected.length == _episodes.length ? tr('取消全选') : tr('全选'),
                ),
              ),
              FilledButton.icon(
                onPressed: _selected.isEmpty ? null : _download,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(tr('下载')),
              ),
            ] else ...[
              FollowPill(
                store: widget.store,
                drama: _drama,
                radius: 10,
                onToggled: _focus.requestFocus,
              ),
              Semantics(
                label: tr('下载选集'),
                button: true,
                excludeSemantics: true,
                child: IconButton(
                  onPressed: _canDownload && _roomy ? _startSelection : null,
                  icon: const Icon(Icons.download_rounded),
                  style: IconButton.styleFrom(fixedSize: const Size.square(44)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _panel() {
    final colors = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: ColoredBox(
        color: colors.surfaceContainerLow,
        child: _episodeList(),
      ),
    );
  }

  Widget _episodeList({bool cine = false}) => EpisodeGrid(
    episodes: _episodes,
    cineGlass: cine,
    touch: cine,
    current: _playback.index,
    selecting: _selecting,
    selected: _selected,
    onSelectionChanged: () => setState(() {}),
    onPick: (index) {
      if (index != _playback.index) unawaited(_playback.play(index));
      _focus.requestFocus();
    },
  );
}
