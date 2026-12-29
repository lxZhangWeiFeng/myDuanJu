import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../components/cine_pressable.dart';
import '../android/player/android_player_chrome.dart';
import '../theme/app_design.dart';
import 'playback_sheets.dart';
import 'player_surface.dart' show formatClock;

bool get castSupported => true;

Future<void> startCast(BuildContext context, PlaybackSession session) async {
  session.pause();
  final navigator = Navigator.of(context);
  CastDevice? picked;
  await showPlayerSheet(
    context,
    (context) => _CastDevices(
      repository: session.repository,
      onPick: (device) {
        picked = device;
        Navigator.pop(context);
      },
    ),
  );
  final device = picked;
  if (device == null || !navigator.mounted) return;
  final result = await navigator.push<(int, double)>(
    MaterialPageRoute(
      builder: (_) => CastPage(session: session, device: device),
    ),
  );
  if (result == null) return;
  final (index, position) = result;
  if (index != session.index ||
      (position - session.currentPosition).abs() > 2) {
    unawaited(session.play(index, position: position, playWhenReady: false));
  }
}

class _CastDevices extends StatefulWidget {
  const _CastDevices({required this.repository, required this.onPick});
  final AppRepository repository;
  final ValueChanged<CastDevice> onPick;

  @override
  State<_CastDevices> createState() => _CastDevicesState();
}

class _CastDevicesState extends State<_CastDevices> {
  List<CastDevice> _devices = const [];
  Timer? _pollTimer;
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    if (_searching) return;
    setState(() {
      _searching = true;
      _devices = const [];
      _error = null;
    });
    try {
      await widget.repository.castDiscoverStart();
      if (!mounted) return;
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(_poll()),
      );
      await _poll();
    } catch (error) {
      _pollTimer?.cancel();
      _pollTimer = null;
      if (mounted) {
        setState(() {
          _error = '$error';
          _searching = false;
        });
      }
    }
  }

  Future<void> _poll() async {
    if (!mounted || !_searching) return;
    try {
      final result = await widget.repository.castDiscoverPoll();
      if (!mounted) return;
      setState(() {
        _devices = result.items;
        _searching = result.searching;
      });
      if (!result.searching) {
        _pollTimer?.cancel();
        _pollTimer = null;
      }
    } catch (error) {
      _pollTimer?.cancel();
      _pollTimer = null;
      if (mounted) {
        setState(() {
          _error = '$error';
          _searching = false;
        });
      }
    }
  }

  Future<void> _manual() async {
    final controller = TextEditingController();
    final address = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('手动输入设备')),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(hintText: tr('输入电视 IP 或设备描述地址')),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('连接')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || address == null || address.trim().isEmpty) return;
    if (_error != null) setState(() => _error = null);
    try {
      final device = await widget.repository.castAddDevice(address);
      if (mounted) widget.onPick(device);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final cine = isAndroidUi(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cine)
          AndroidPlayerHeader(
            title: tr('选择投屏设备'),
            onClose: () => Navigator.pop(context),
            actions: [
              AndroidPlayerAction(
                icon: Icons.refresh_rounded,
                label: tr('重新搜索'),
                glass: false,
                onPressed: _searching ? null : _search,
              ),
            ],
          )
        else
          SheetHeader(
            children: [
              Expanded(
                child: Text(
                  tr('选择投屏设备'),
                  style: AppDesign.of(context).pageTitle,
                ),
              ),
              IconButton(
                onPressed: _searching ? null : _search,
                icon: const Icon(Icons.refresh_rounded),
                tooltip: tr('重新搜索'),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
                tooltip: tr('关闭'),
              ),
            ],
          ),
        SizedBox(
          height: 48,
          child: TextButton.icon(
            onPressed: _manual,
            icon: const Icon(Icons.dns_outlined),
            label: Text(tr('手动输入设备')),
          ),
        ),
        if (Platform.isIOS)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.airplay_rounded),
                title: Text(tr('AirPlay 隔空播放')),
                subtitle: Text(tr('打开系统投屏设备选择器')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => unawaited(AppDevice.showAirPlayPicker()),
              ),
            ),
          ),
        Expanded(
          child: _devices.isEmpty && _searching
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _devices.isEmpty
              ? _message(_error!)
              : _devices.isEmpty
              ? _message(
                  tr('没有找到可投屏的设备。\n请确认电视或盒子已开机，并且和本机连着同一个 Wi-Fi，然后重新搜索。'),
                )
              : ListView(
                  padding: cine
                      ? const EdgeInsets.fromLTRB(12, 4, 12, 16)
                      : null,
                  children: [
                    if (_searching) const LinearProgressIndicator(minHeight: 2),
                    if (_error case final error?)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                          child: Text(
                            error,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ),
                    for (final device in _devices)
                      if (cine)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: CinePressable(
                            expand: true,
                            semanticLabel: device.name,
                            haptic: CineHaptic.selection,
                            borderRadius: playerPanelRadius,
                            onTap: () => widget.onPick(device),
                            child: AndroidPlayerGlass(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              child: Row(
                                spacing: 10,
                                children: [
                                  const Icon(Icons.tv_rounded),
                                  Expanded(
                                    child: Text(
                                      device.name,
                                      style: playerStatusStyle,
                                    ),
                                  ),
                                  const Icon(Icons.chevron_right_rounded),
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        ListTile(
                          leading: const Icon(Icons.tv_rounded),
                          title: Text(device.name),
                          onTap: () => widget.onPick(device),
                        ),
                  ],
                ),
        ),
      ],
    );
  }
}

class CastPage extends StatefulWidget {
  const CastPage({super.key, required this.session, required this.device});
  final PlaybackSession session;
  final CastDevice device;

  @override
  State<CastPage> createState() => _CastPageState();
}

class _CastPageState extends State<CastPage> {
  late int _index = widget.session.index;
  Timer? _timer;
  Future<void> _pending = Future.value();
  String _state = 'loading';
  String? _error;
  double? _drag;
  double _position = 0;
  double _duration = 0;
  int _ticks = 0;
  int _failures = 0;
  bool _busy = false;
  bool _started = false;
  bool _played = false;
  bool _polling = false;
  bool _leaving = false;
  bool _intent = true;
  bool _canVolume = false;
  int _volume = 0;
  bool _volumeKnown = false;
  bool _muted = false;
  Timer? _volumeTimer;
  int? _pendingVolume;

  PlaybackSession get _session => widget.session;
  List<Episode> get _episodes => _session.detail.episodes;

  @override
  void initState() {
    super.initState();
    _canVolume = widget.device.hasVolume;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _play(_index, position: _session.currentPosition);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _volumeTimer?.cancel();
    MediaControls.instance.release(this);
    if (!_leaving) {
      unawaited(
        _session.repository.castControl('stop').catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  void _play(int index, {double position = 0}) {
    if (_busy || _leaving) return;
    setState(() {
      _busy = true;
      _started = false;
      _played = false;
      _error = null;
      _index = index;
      _position = position;
      _duration = 0;
      _state = 'loading';
      _intent = true;
    });
    _syncMedia();
    _pending = () async {
      try {
        await _session.repository.castPlay(
          widget.device,
          _session.detail.drama,
          _episodes[index],
          quality: _session.quality,
          position: position,
        );
        _started = true;
      } catch (error) {
        _error = '$error';
      }
      _busy = false;
      if (mounted) {
        setState(() {});
        _syncMedia();
      }
    }();
  }

  void _syncMedia() {
    final episode = _episodes[_index];
    MediaControls.instance.update(
      this,
      MediaState(
        title: _session.detail.drama.title,
        subtitle: '${episode.title} · ${widget.device.name}',
        artwork: _session.repository.knownCover(_session.detail.drama) ?? '',
        active: _intent && !_leaving && (_busy || _started),
        playing: !_busy && _state == 'playing',
        position: Duration(milliseconds: (_position * 1000).round()),
        duration: Duration(milliseconds: (_duration * 1000).round()),
        rate: 1,
        hasPrevious: _index > 0,
        hasNext: _index + 1 < _episodes.length,
        remote: true,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (!mounted || !_started || _busy || _leaving) return;
    switch (command) {
      case MediaCommand.play:
        _setPlaying(true);
      case MediaCommand.pause:
        _setPlaying(false);
      case MediaCommand.toggle:
        _setPlaying(_state != 'playing');
      case MediaCommand.next:
        if (_index + 1 < _episodes.length) _play(_index + 1);
      case MediaCommand.previous:
        if (_index > 0) _play(_index - 1);
      case MediaCommand.seek:
        if (position == null || _duration <= 0) return;
        setState(() => _position = position.inMilliseconds / 1000);
        unawaited(_control('seek', position: _position));
    }
  }

  void _setPlaying(bool playing) {
    _intent = playing;
    _syncMedia();
    unawaited(_control(playing ? 'resume' : 'pause'));
  }

  Future<void> _poll() async {
    if (!_started || _busy || _polling || _leaving) return;
    _polling = true;
    try {
      final status = await _session.repository.castStatus();
      if (!mounted || _busy || _leaving) return;
      _failures = 0;
      var ended = false;
      if (status.state == 'playing' || status.state == 'paused') {
        _played = true;
        if (status.state == 'playing' && _state != 'playing') _intent = true;
        _position = status.position;
        if (status.duration > 0) _duration = status.duration;
        _canVolume = status.canVolume;
        if (status.canVolume) {
          if (status.volumeKnown && _pendingVolume == null) {
            _volume = status.volume.clamp(0, 100);
            _volumeKnown = true;
          }
          if (status.mutedKnown) {
            _muted = status.muted;
          }
        } else {
          _volumeKnown = false;
        }
        if (++_ticks % 5 == 0) _save();
      } else if (status.state == 'stopped' && _played) {
        _played = false;
        ended = _duration > 0 && _position >= _duration - 5;
        if (ended) _position = _duration;
        _save();
      }
      setState(() {
        _state = status.state;
        _error = null;
      });
      if (ended && _index + 1 < _episodes.length) {
        _play(_index + 1);
      } else {
        if (ended) _intent = false;
        _syncMedia();
      }
    } catch (error) {
      if (mounted && !_busy && ++_failures >= 3) {
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _save() {
    if (_position < .1) return;
    unawaited(
      _session.store
          .saveWatch(
            WatchEntry(
              drama: _session.repository.catalogUpdates.current(
                _session.detail.drama,
              ),
              episode: _episodes[_index].number,
              position: _position,
              duration: _duration,
              updatedAt: DateTime.now(),
            ),
            quiet: true,
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _control(String command, {double position = 0}) async {
    try {
      await _session.repository.castControl(command, position: position);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  void _queueVolume(int value, {bool flush = false}) {
    final next = value.clamp(0, 100);
    if (mounted) setState(() => _volume = next);
    _pendingVolume = next;
    _volumeTimer?.cancel();
    if (flush) {
      _pendingVolume = null;
      unawaited(_sendVolume(next));
    } else {
      _volumeTimer = Timer(const Duration(milliseconds: 250), () {
        final pending = _pendingVolume;
        _pendingVolume = null;
        if (pending != null) unawaited(_sendVolume(pending));
      });
    }
  }

  Future<void> _sendVolume(int value) async {
    try {
      await _session.repository.castSetVolume(value);
      if (mounted && !_volumeKnown) setState(() => _volumeKnown = true);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _setMute(bool muted) async {
    setState(() => _muted = muted);
    try {
      await _session.repository.castSetMute(muted);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _chooseEpisode() async {
    if (_busy || _leaving) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: GridView.builder(
            shrinkWrap: true,
            itemCount: _episodes.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.5,
            ),
            itemBuilder: (context, index) => OutlinedButton(
              style: index == _index
                  ? OutlinedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    )
                  : null,
              onPressed: () => Navigator.pop(context, index),
              child: Text('${_episodes[index].number}'),
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted && picked != _index) _play(picked);
  }

  Widget _volumeControls() {
    if (!_canVolume) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Row(
          children: [
            IconButton(
              onPressed: () => unawaited(_setMute(!_muted)),
              icon: Icon(
                _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              ),
              tooltip: _muted ? tr('取消静音') : tr('静音'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
            IconButton(
              onPressed: _volumeKnown
                  ? () => _queueVolume(_volume - 5, flush: true)
                  : null,
              icon: const Icon(Icons.remove_rounded),
              tooltip: tr('降低音量'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
            Expanded(
              child: Slider(
                value: _volume.toDouble(),
                min: 0,
                max: 100,
                label: '$_volume',
                onChanged: _volumeKnown
                    ? (value) => _queueVolume(value.round())
                    : null,
                onChangeEnd: _volumeKnown
                    ? (value) => _queueVolume(value.round(), flush: true)
                    : null,
              ),
            ),
            IconButton(
              onPressed: _volumeKnown
                  ? () => _queueVolume(_volume + 5, flush: true)
                  : null,
              icon: const Icon(Icons.add_rounded),
              tooltip: tr('提高音量'),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exit() async {
    if (_leaving) return;
    setState(() => _leaving = true);
    _timer?.cancel();
    _save();
    final navigator = Navigator.of(context);
    await _pending;
    try {
      await _session.repository.castControl('stop');
    } catch (_) {}
    if (mounted) navigator.pop((_index, _position));
  }

  String get _label {
    if (_leaving) return tr('正在结束投屏…');
    if (_busy) return tr('正在连接「{0}」…', [widget.device.name]);
    if (!_started) return tr('投屏没有成功');
    return switch (_state) {
      'playing' => tr('正在播放'),
      'paused' => tr('已暂停'),
      'loading' => tr('电视正在加载…'),
      _ => tr('已停止'),
    };
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: playerTheme(context),
    child: Builder(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final active = _started && !_busy && !_leaving;
        final seekable = active && _duration > 0;
        final max = _duration > 0 ? _duration : 1.0;
        final shown = (_drag ?? _position).clamp(0.0, max);
        final muted = AppDesign.of(
          context,
        ).meta.copyWith(color: colors.onSurfaceVariant);
        final cine = isAndroidUi(context);
        final clock =
            '${formatClock(Duration(milliseconds: (shown * 1000).round()))} / ${formatClock(Duration(milliseconds: (_duration * 1000).round()))}';
        final title =
            '${_session.detail.drama.title} · ${_episodes[_index].title}';
        final guidance = Platform.isAndroid
            ? tr('投屏期间可以切到后台或熄屏，但不要从最近任务里划掉应用：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。')
            : tr('投屏期间请保持应用运行：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。');
        final slider = Slider(
          value: shown,
          max: max,
          semanticFormatterCallback: cine
              ? (value) =>
                    formatClock(Duration(milliseconds: (value * 1000).round()))
              : null,
          onChanged: seekable ? (value) => setState(() => _drag = value) : null,
          onChangeEnd: (value) {
            setState(() {
              _drag = null;
              _position = value;
            });
            unawaited(_control('seek', position: value));
          },
        );
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_exit());
          },
          child: Scaffold(
            appBar: AppBar(
              leading: cine
                  ? AndroidPlayerAction(
                      icon: Icons.arrow_back_rounded,
                      label: tr('返回'),
                      glass: false,
                      onPressed: _exit,
                    )
                  : BackButton(onPressed: _exit),
              title: Text(tr('投屏')),
            ),
            body: cine
                ? _androidCastBody(
                    context,
                    active: active,
                    title: title,
                    clock: clock,
                    slider: slider,
                    guidance: guidance,
                  )
                : SafeArea(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: AppLayoutWidth.compactDialog,
                          ),
                          child: Column(
                            spacing: 12,
                            children: [
                              Icon(
                                Icons.cast_connected_rounded,
                                size: 56,
                                color: colors.primary,
                              ),
                              Text(
                                widget.device.name,
                                textAlign: TextAlign.center,
                                style: AppDesign.of(context).pageTitle,
                              ),
                              Text(title, textAlign: TextAlign.center),
                              SizedBox(
                                height: 48,
                                child: OutlinedButton.icon(
                                  onPressed: _chooseEpisode,
                                  icon: const Icon(Icons.list_rounded),
                                  label: Text(tr('选集')),
                                ),
                              ),
                              _volumeControls(),
                              Text(_label, style: muted),
                              if (_error case final error?)
                                Text(
                                  error,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: colors.error),
                                ),
                              slider,
                              Text(
                                clock,
                                style: muted.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                spacing: 16,
                                children: [
                                  IconButton(
                                    onPressed: !_busy && !_leaving && _index > 0
                                        ? () => _play(_index - 1)
                                        : null,
                                    icon: const Icon(
                                      Icons.skip_previous_rounded,
                                    ),
                                    iconSize: 32,
                                    tooltip: tr('上一集'),
                                  ),
                                  if (_started || _busy)
                                    IconButton.filled(
                                      onPressed: active
                                          ? () =>
                                                _setPlaying(_state != 'playing')
                                          : null,
                                      icon: Icon(
                                        _state == 'playing'
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                      ),
                                      iconSize: 40,
                                      tooltip: _state == 'playing'
                                          ? tr('暂停')
                                          : tr('播放'),
                                    )
                                  else
                                    IconButton.filled(
                                      onPressed: _leaving
                                          ? null
                                          : () => _play(
                                              _index,
                                              position: _position,
                                            ),
                                      icon: const Icon(Icons.refresh_rounded),
                                      iconSize: 40,
                                      tooltip: tr('重试'),
                                    ),
                                  IconButton(
                                    onPressed:
                                        !_busy &&
                                            !_leaving &&
                                            _index + 1 < _episodes.length
                                        ? () => _play(_index + 1)
                                        : null,
                                    icon: const Icon(Icons.skip_next_rounded),
                                    iconSize: 32,
                                    tooltip: tr('下一集'),
                                  ),
                                ],
                              ),
                              FilledButton.tonal(
                                onPressed: _leaving ? null : _exit,
                                child: Text(tr('结束投屏')),
                              ),
                              Text(
                                guidance,
                                textAlign: TextAlign.center,
                                style: muted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        );
      },
    ),
  );

  Widget _androidCastBody(
    BuildContext context, {
    required bool active,
    required String title,
    required String clock,
    required Widget slider,
    required String guidance,
  }) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final playing = _state == 'playing';
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.primaryContainer.withValues(alpha: .44),
            design.canvas,
            Colors.black,
          ],
          stops: const [0, .55, 1],
        ),
      ),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppLayoutWidth.compactDialog,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  AndroidPlayerGlass(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      spacing: 8,
                      children: [
                        Icon(
                          Icons.cast_connected_rounded,
                          size: 44,
                          color: colors.primary,
                        ),
                        Semantics(
                          header: true,
                          child: Text(
                            widget.device.name,
                            style: design.pageTitle,
                            textAlign: TextAlign.center,
                          ),
                        ),
                        Text(
                          title,
                          style: design.body,
                          textAlign: TextAlign.center,
                        ),
                        SizedBox(
                          height: 48,
                          child: OutlinedButton.icon(
                            onPressed: _chooseEpisode,
                            icon: const Icon(Icons.list_rounded),
                            label: Text(tr('选集')),
                          ),
                        ),
                        _volumeControls(),
                        Text(
                          _label,
                          style: playerStatusStyle.copyWith(color: playerMuted),
                        ),
                        if (_error case final error?)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              error,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                      ],
                    ),
                  ),
                  AndroidPlayerGlass(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    child: Column(
                      spacing: 8,
                      children: [
                        SizedBox(height: 48, child: slider),
                        Text(clock, style: playerStatusStyle),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 10,
                          children: [
                            AndroidPlayerAction(
                              icon: Icons.skip_previous_rounded,
                              label: tr('上一集'),
                              iconSize: 22,
                              onPressed: !_busy && !_leaving && _index > 0
                                  ? () => _play(_index - 1)
                                  : null,
                            ),
                            if (_started || _busy)
                              AndroidPlayerAction(
                                icon: playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                label: playing ? tr('暂停') : tr('播放'),
                                size: 48,
                                iconSize: 26,
                                emphasized: active,
                                onPressed: active
                                    ? () => _setPlaying(!playing)
                                    : null,
                              )
                            else
                              AndroidPlayerAction(
                                icon: Icons.refresh_rounded,
                                label: tr('重试'),
                                size: 48,
                                iconSize: 23,
                                emphasized: !_leaving,
                                onPressed: _leaving
                                    ? null
                                    : () => _play(_index, position: _position),
                              ),
                            AndroidPlayerAction(
                              icon: Icons.skip_next_rounded,
                              label: tr('下一集'),
                              iconSize: 22,
                              onPressed:
                                  !_busy &&
                                      !_leaving &&
                                      _index + 1 < _episodes.length
                                  ? () => _play(_index + 1)
                                  : null,
                            ),
                          ],
                        ),
                        AndroidPlayerAction(
                          icon: Icons.stop_circle_outlined,
                          label: tr('结束投屏'),
                          text: tr('结束投屏'),
                          onPressed: _leaving ? null : _exit,
                        ),
                      ],
                    ),
                  ),
                  Text(
                    guidance,
                    textAlign: TextAlign.center,
                    style: design.meta.copyWith(color: playerMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
