import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_chrome.dart';
import 'player_input.dart';
import 'player_surface.dart';
import 'portrait_player_page.dart' show EpisodeSheet, SeasonSheet;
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
  final _selection = EpisodeDownloadSelection();
  Set<int> get _selected => _selection.indexes;
  Timer? _hintTimer;
  late bool _wide = widget.padFullscreen == null && widget.store.playerWide;
  bool _windowFullscreen = false;
  LogicalKeyboardKey? _seekKey;
  int? _seekEpisode;
  late final _inputs = PlayerInputController(
    session: () => _playback,
    scope: PlayerInputScope.video,
    onFullscreen: () => unawaited(_toggleFullscreen()),
    onHint: _say,
  );
  bool get _selecting => _selection.active;

  PlaybackSession get _playback => widget.handle.session;
  Drama get _drama => _playback.detail.drama;
  List<Episode> get _episodes => _playback.detail.episodes;
  bool get _fullscreen => widget.padFullscreen?.value ?? _windowFullscreen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
    _playback.addListener(_catalogChanged);
  }

  @override
  void dispose() {
    _playback.removeListener(_catalogChanged);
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
    if (state != AppLifecycleState.resumed) {
      _inputs.clearHeldKeys();
      _cancelSeekBoost();
    }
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

  bool get _roomy => AppBreakpoints.isWide(AppBreakpoints.of(context) - 32);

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

  void _catalogChanged() {
    if (_selection.invalidate(context, _playback.detail)) setState(() {});
  }

  void _startSelection() {
    setState(() => _selection.reset(_playback.detail));
    _focus.requestFocus();
  }

  void _endSelection() {
    setState(() => _selection.reset());
    _focus.requestFocus();
  }

  void _download() {
    final detail = _playback.detail;
    final episodes = _selection.resolve(context, detail);
    _endSelection();
    if (episodes != null && episodes.isNotEmpty) {
      unawaited(downloadEpisodes(context, widget.store, detail, episodes));
    }
  }

  Future<void> _openEpisodes() => showPlayerSheet(
    context,
    (_) => EpisodeSheet(
      session: _playback,
      onSeasons: () => unawaited(_openSeasons()),
      canDownload: _canDownload,
      onDownload: (detail, episodes) {
        if (mounted) {
          unawaited(downloadEpisodes(context, widget.store, detail, episodes));
        }
      },
    ),
  );

  Future<void> _openSeasons() async {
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
      await _openEpisodes();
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
    if (PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false) {
      if (event is KeyUpEvent) {
        _inputs.releaseKey(event);
        if (key == _seekKey) _cancelSeekBoost();
      }
      return false;
    }
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    if (key == _seekKey && event is KeyUpEvent) {
      _inputs.releaseKey(event);
      _seekKey = null;
      final sameEpisode = _seekEpisode == _playback.index;
      _seekEpisode = null;
      if (!_playback.endBoost() && sameEpisode) _seek(5);
      PlayerKeyClaim.claim(event);
      return true;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape &&
        focusedTextField() == null &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) _back();
      PlayerKeyClaim.claim(event);
      return true;
    }
    final action = _inputs.keyAction(event, canvas: _focus);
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
    final panel = _roomy && (!_wide || _selecting);
    final dark = playerDarkTheme(context);
    final surface = ClipRRect(
      key: _surfaceKey,
      borderRadius: _filled ? BorderRadius.zero : playerPanelRadius,
      child: ColoredBox(
        color: Colors.black,
        child: PlayerSurface(
          handle: widget.handle,
          hint: _hint,
          touch: isTouchPlatform(context),
          fullscreen: _fullscreen,
          wide: _wide,
          onFullscreen: () => unawaited(_toggleFullscreen()),
          onWide: _toggleWide,
          onWheel: (event) => _inputs.wheel(event, context),
          onPointerDown: (event) => _inputs.pointerDown(event, context),
          onMiniWindow: widget.onMiniWindow,
          onEpisodes: !_selecting && (_filled || !panel) ? _openEpisodes : null,
          onSurface: _focus.requestFocus,
          onSay: _say,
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
        child: Theme(
          data: dark,
          child: Scaffold(
            backgroundColor: _filled ? Colors.black : dark.colorScheme.surface,
            bottomNavigationBar: _selecting && (!panel || _filled)
                ? SafeArea(top: false, child: _batchBar())
                : null,
            body: _filled
                ? SafeArea(child: surface)
                : SafeArea(
                    child: ListenableBuilder(
                      listenable: _playback,
                      builder: (context, _) => Column(
                        children: [
                          _header(),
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
                                      child: _panel(),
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
      ),
    );
  }

  Widget _header() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
    child: PlayerGlass(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        spacing: 6,
        children: [
          PlayerAction(
            icon: Icons.arrow_back_rounded,
            label: tr('返回'),
            glass: false,
            onPressed: _back,
          ),
          Expanded(
            child: PlayerTitle(
              title: _drama.title,
              episode: _playback.episode.label,
            ),
          ),
          PlayerFollowAction(
            store: widget.store,
            drama: _drama,
            onToggled: _focus.requestFocus,
            glass: false,
          ),
          if (!_selecting && _canDownload && _roomy)
            PlayerAction(
              icon: Icons.download_rounded,
              label: tr('下载选集'),
              glass: false,
              onPressed: _startSelection,
            ),
        ],
      ),
    ),
  );

  Widget _batchBar() {
    final all = _selected.length == _episodes.length;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: PlayerBatchBar(
        count: _selected.length,
        all: all,
        onCancel: _endSelection,
        onToggleAll: () => setState(() {
          all
              ? _selected.clear()
              : _selected.addAll(List.generate(_episodes.length, (i) => i));
        }),
        onDownload: _selected.isEmpty ? null : _download,
      ),
    );
  }

  Widget _panel() {
    return PlayerGlass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: PlayerHeader(
              title: _selecting ? tr('下载选集') : tr('选集'),
              subtitle: tr('共 {0} 集', [_episodes.length]),
            ),
          ),
          Expanded(child: _episodeList()),
          if (_selecting) _batchBar(),
        ],
      ),
    );
  }

  Widget _episodeList() => EpisodeGrid(
    episodes: _episodes,
    cineGlass: true,
    touch: isTouchPlatform(context),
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
