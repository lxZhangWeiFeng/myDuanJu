import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../components/cine_pressable.dart';
import '../android/player/android_player_chrome.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import 'episode_grid.dart';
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
  bool _polling = false;
  bool _adding = false;
  bool _manualDialogOpen = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    if (_searching || _adding) return;
    setState(() {
      _searching = true;
      _devices = const [];
      _error = null;
    });
    try {
      await AppDevice.setCastMulticastLock(true);
      if (!mounted) {
        await AppDevice.setCastMulticastLock(false);
        return;
      }
      await widget.repository.castDiscoverStart();
      if (!mounted) {
        try {
          await widget.repository.castDiscoverStop();
        } finally {
          await AppDevice.setCastMulticastLock(false);
        }
        return;
      }
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(_poll()),
      );
      await _poll();
    } catch (error) {
      _abortSearch();
      if (mounted) {
        setState(() => _error = '$error');
      }
    }
  }

  void _finishSearch() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _searching = false;
    unawaited(AppDevice.setCastMulticastLock(false));
  }

  void _abortSearch() {
    _finishSearch();
    unawaited(widget.repository.castDiscoverStop().catchError((Object _) {}));
  }

  Future<void> _poll() async {
    if (!mounted || !_searching || _polling) return;
    _polling = true;
    try {
      final result = await widget.repository.castDiscoverPoll();
      if (!mounted) return;
      setState(() {
        _devices = result.items;
        _searching = result.searching;
        if (!result.searching) _finishSearch();
      });
    } catch (error) {
      _abortSearch();
      if (mounted) {
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _manual() async {
    if (_adding || _manualDialogOpen) return;
    _manualDialogOpen = true;
    final controller = TextEditingController();
    var submitted = false;
    try {
      final address = await showDialog<String>(
        context: context,
        builder: (context) {
          void submit(String value) {
            if (submitted) return;
            submitted = true;
            Navigator.pop(context, value);
          }

          return AlertDialog(
            title: Text(tr('手动输入设备')),
            content: TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(hintText: tr('输入电视 IP 或设备描述地址')),
              onSubmitted: submit,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('取消')),
              ),
              FilledButton(
                onPressed: () => submit(controller.text),
                child: Text(tr('连接')),
              ),
            ],
          );
        },
      );
      if (!mounted || address == null || address.trim().isEmpty) return;
      setState(() {
        _adding = true;
        _error = null;
      });
      final device = await widget.repository.castAddDevice(address);
      if (mounted) widget.onPick(device);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      controller.dispose();
      _manualDialogOpen = false;
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  void dispose() {
    _abortSearch();
    super.dispose();
  }

  String? _address(CastDevice device) {
    final host = Uri.tryParse(device.id)?.host;
    return host == null || host.isEmpty ? null : host;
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
                onPressed: _searching || _adding ? null : _search,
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
                onPressed: _searching || _adding ? null : _search,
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
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 8,
            children: [
              if (_adding)
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              if (cine)
                AndroidPlayerAction(
                  icon: Icons.dns_outlined,
                  label: tr('手动输入设备'),
                  text: tr('手动输入设备'),
                  onPressed: _adding ? null : _manual,
                )
              else
                TextButton.icon(
                  onPressed: _adding ? null : _manual,
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(tr('手动输入设备')),
                ),
            ],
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
                            onTap: _adding ? null : () => widget.onPick(device),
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
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      spacing: 4,
                                      children: [
                                        Text(
                                          device.name,
                                          style: playerStatusStyle,
                                        ),
                                        if (_address(device)
                                            case final address?)
                                          Text(
                                            address,
                                            style: playerStatusStyle.copyWith(
                                              color: playerMuted,
                                            ),
                                          ),
                                      ],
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
                          subtitle: switch (_address(device)) {
                            final address? => Text(address),
                            null => null,
                          },
                          onTap: _adding ? null : () => widget.onPick(device),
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
  late int _syncedIndex = widget.session.index;
  late double _syncedPosition = widget.session.currentPosition;
  late CastDevice _device = widget.device;
  int _playVersion = 0;
  int _seekEpoch = 0;
  int? _deferredEpisode;
  double? _seekGuardPosition;
  DateTime? _seekGuardUntil;
  bool _progressKnown = false;
  bool _choosing = false;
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
    _canVolume = _device.hasVolume;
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

  void _play(
    int index, {
    double position = 0,
    CastDevice? device,
    bool force = false,
  }) {
    if (!mounted || (_busy && !force) || _leaving) return;
    _save();
    final version = ++_playVersion;
    _seekEpoch++;
    _deferredEpisode = null;
    _volumeTimer?.cancel();
    _pendingVolume = null;
    _seekGuardPosition = null;
    _seekGuardUntil = null;
    setState(() {
      _device = device ?? _device;
      _busy = true;
      _started = false;
      _played = false;
      _progressKnown = false;
      _error = null;
      _index = index;
      _position = position;
      _drag = null;
      _duration = 0;
      _state = 'loading';
      _canVolume = _device.hasVolume;
      _volumeKnown = false;
      _muted = false;
      _ticks = 0;
      _failures = 0;
    });
    if (position > 0) _guardSeek(position);
    _syncMedia();
    _pending = () async {
      try {
        await _session.repository.castPlay(
          _device,
          _session.detail.drama,
          _episodes[index],
          quality: _session.quality,
          position: position,
          routeIndex: _session.routeIndex,
        );
        if (!mounted || _leaving || version != _playVersion) return;
        _started = true;
        if (position > 0) _guardSeek(position);
      } catch (error) {
        if (version != _playVersion || !mounted || _leaving) return;
        _error = '$error';
      } finally {
        if (version == _playVersion && mounted && !_leaving) {
          setState(() => _busy = false);
          _syncMedia();
        }
      }
    }();
  }

  void _retry() => _play(
    _index,
    position: _duration > 0 && _position >= _duration - 5 ? 0 : _position,
  );

  bool get _seekGuarded =>
      _seekGuardPosition != null &&
      _seekGuardUntil != null &&
      DateTime.now().isBefore(_seekGuardUntil!);

  void _clearSeekGuard() {
    _seekGuardPosition = null;
    _seekGuardUntil = null;
  }

  void _guardSeek(double position) {
    _seekGuardPosition = position;
    _seekGuardUntil = DateTime.now().add(const Duration(seconds: 2));
  }

  bool _acceptPosition(double position) {
    if (!position.isFinite || position < 0) return false;
    if (_seekGuarded && (position - _seekGuardPosition!).abs() > 3) {
      return false;
    }
    _clearSeekGuard();
    return true;
  }

  void _seekTo(double position) {
    if (!_started || _busy || _leaving || _duration <= 0) return;
    final target = position.clamp(0.0, _duration);
    _seekEpoch++;
    setState(() {
      _drag = null;
      _position = target;
      _guardSeek(target);
    });
    _syncMedia();
    unawaited(_control('seek', position: target));
  }

  void _syncMedia() {
    final episode = _episodes[_index];
    MediaControls.instance.update(
      this,
      MediaState(
        title: _session.detail.drama.title,
        subtitle: '${episode.title} · ${_device.name}',
        artwork: _session.repository.knownCover(_session.detail.drama) ?? '',
        active: !_leaving && (_busy || _started),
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
    if (!mounted || _busy || _leaving) return;
    switch (command) {
      case MediaCommand.play:
        if (_started) {
          _setPlaying(true);
        } else {
          _retry();
        }
      case MediaCommand.pause:
        if (_started) _setPlaying(false);
      case MediaCommand.toggle:
        if (_started) {
          _setPlaying(_state != 'playing');
        } else {
          _retry();
        }
      case MediaCommand.next:
        if (_index + 1 < _episodes.length) _play(_index + 1);
      case MediaCommand.previous:
        if (_index > 0) _play(_index - 1);
      case MediaCommand.seek:
        if (_started && position != null) {
          _seekTo(position.inMilliseconds / 1000);
        }
    }
  }

  void _setPlaying(bool playing) {
    setState(() => _state = playing ? 'playing' : 'paused');
    _syncMedia();
    unawaited(_control(playing ? 'resume' : 'pause'));
  }

  Future<void> _poll() async {
    if (!_started || _busy || _polling || _leaving) return;
    _polling = true;
    final version = _playVersion;
    final seekEpoch = _seekEpoch;
    try {
      final status = await _session.repository.castStatus();
      if (!mounted ||
          _busy ||
          _leaving ||
          version != _playVersion ||
          seekEpoch != _seekEpoch) {
        return;
      }
      _failures = 0;
      if (!_seekGuarded) _clearSeekGuard();
      var ended = false;
      if (status.state == 'playing' || status.state == 'paused') {
        _played = true;
        if (_acceptPosition(status.position)) {
          _position = status.position;
          if (_position >= .1) {
            _progressKnown = true;
            _syncedIndex = _index;
            _syncedPosition = _position;
          }
        }
        if (status.duration.isFinite && status.duration > 0) {
          _duration = status.duration;
        }
        _canVolume = status.canVolume;
        if (status.canVolume) {
          if (status.volumeKnown) {
            if (_pendingVolume == null) _volume = status.volume.clamp(0, 100);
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
        final seekingAwayFromEnd =
            _seekGuarded && _seekGuardPosition! < _duration - 5;
        ended =
            !seekingAwayFromEnd && _duration > 0 && _position >= _duration - 5;
        if (ended) _clearSeekGuard();
        if (ended && _progressKnown) {
          _position = _duration;
          _syncedPosition = _position;
        }
        _save();
      }
      final preferences = _session.store.playbackPreferences;
      final stopAtEpisodeEnd = _session.sleepAtEpisodeEnd;
      if (ended && stopAtEpisodeEnd) _session.setSleepTimer();
      final replay =
          ended &&
          !stopAtEpisodeEnd &&
          preferences.loop == PlaybackLoop.episode;
      final next =
          ended &&
          !replay &&
          !stopAtEpisodeEnd &&
          preferences.autoAdvance &&
          _index + 1 < _episodes.length;
      final deferAdvance = _choosing && (replay || next);
      setState(() {
        _state = status.state;
        _error = null;
        if (ended && (deferAdvance || !replay && !next)) _started = false;
      });
      if (deferAdvance) {
        _deferredEpisode = replay ? _index : _index + 1;
        _syncMedia();
      } else if (replay) {
        _play(_index);
      } else if (next) {
        _play(_index + 1);
      } else {
        _syncMedia();
      }
    } catch (error) {
      if (mounted &&
          !_busy &&
          !_leaving &&
          version == _playVersion &&
          seekEpoch == _seekEpoch &&
          ++_failures >= 3) {
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _save() {
    if (_session.incognito || _position < .1) return;
    if (!_started || !_progressKnown || _syncedIndex != _index) return;
    unawaited(
      _session.store
          .saveWatch(
            WatchEntry(
              drama: _session.repository.catalogUpdates.current(
                _session.detail.drama,
              ),
              episode: _episodes[_index].number,
              position: _syncedPosition,
              duration: _duration,
              updatedAt: DateTime.now(),
            ),
            quiet: true,
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _control(String command, {double position = 0}) async {
    final version = _playVersion;
    try {
      await _session.repository.castControl(command, position: position);
    } catch (error) {
      if (mounted && !_leaving && version == _playVersion) {
        setState(() => _error = '$error');
      }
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
    final version = _playVersion;
    try {
      await _session.repository.castSetVolume(value);
      if (mounted && !_leaving && version == _playVersion && !_volumeKnown) {
        setState(() => _volumeKnown = true);
      }
    } catch (error) {
      if (mounted && !_leaving && version == _playVersion) {
        setState(() => _error = '$error');
      }
    }
  }

  Future<void> _setMute(bool muted) async {
    final version = _playVersion;
    setState(() => _muted = muted);
    try {
      await _session.repository.castSetMute(muted);
    } catch (error) {
      if (mounted && !_leaving && version == _playVersion) {
        setState(() => _error = '$error');
      }
    }
  }

  void _resumeDeferredEpisode() {
    final index = _deferredEpisode;
    _deferredEpisode = null;
    if (index != null && mounted && !_leaving) _play(index);
  }

  Future<void> _chooseEpisode() async {
    if (_leaving || _choosing) return;
    _choosing = true;
    int? picked;
    try {
      await showPlayerSheet(
        context,
        (context) => _CastEpisodeSheet(
          episodes: _episodes,
          current: _index,
          onPick: (index) {
            picked = index;
            Navigator.pop(context);
          },
        ),
      );
    } finally {
      _choosing = false;
    }
    if (!mounted || _leaving) return;
    final index = picked;
    if (index != null &&
        (index != _index || _busy || _deferredEpisode != null)) {
      _play(index, force: true);
    } else {
      _resumeDeferredEpisode();
    }
  }

  Future<void> _switchDevice() async {
    if (_leaving || _choosing) return;
    _choosing = true;
    CastDevice? picked;
    try {
      await showPlayerSheet(
        context,
        (context) => _CastDevices(
          repository: _session.repository,
          onPick: (device) {
            picked = device;
            Navigator.pop(context);
          },
        ),
      );
    } finally {
      _choosing = false;
    }
    if (!mounted || _leaving) return;
    final device = picked;
    if (device != null &&
        (device.id != _device.id || _busy || _deferredEpisode != null)) {
      final target = _deferredEpisode ?? _index;
      final ended = _duration > 0 && _position >= _duration - 5;
      final position = _deferredEpisode != null || ended ? 0.0 : _position;
      _play(target, position: position, device: device, force: true);
    } else {
      _resumeDeferredEpisode();
    }
  }

  Widget _castAction(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool text = false,
    bool emphasized = false,
    String? caption,
  }) {
    if (isAndroidUi(context)) {
      return AndroidPlayerAction(
        icon: icon,
        caption: caption,
        label: label,
        text: text ? label : null,
        emphasized: emphasized,
        size: emphasized ? 64 : AndroidPlayerAction.defaultHitSize,
        iconSize: emphasized ? 26 : 20,
        onPressed: onPressed,
      );
    }
    if (text) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
      );
    }
    if (emphasized) {
      return IconButton.filled(
        onPressed: onPressed,
        icon: Icon(icon),
        iconSize: 32,
        constraints: const BoxConstraints(minWidth: 64, minHeight: 64),
        tooltip: label,
      );
    }
    if (caption != null) {
      return IconButton(
        onPressed: onPressed,
        icon: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 2,
          children: [
            Icon(icon),
            Text(
              caption,
              style: AppDesign.of(context).meta.copyWith(
                fontSize: 11,
                height: 1.1,
                color: onPressed == null
                    ? Theme.of(context).disabledColor
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ],
        ),
        tooltip: label,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      );
    }
    return IconButton(
      onPressed: onPressed,
      icon: Icon(icon),
      tooltip: label,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    );
  }

  Widget _panel(
    BuildContext context, {
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
  }) => isAndroidUi(context)
      ? AndroidPlayerGlass(padding: padding, child: child)
      : Card(
          margin: EdgeInsets.zero,
          child: Padding(padding: padding, child: child),
        );

  Widget _volumeControls(BuildContext context) {
    final enabled = _started && !_busy && !_leaving && _canVolume;
    final known = enabled && _volumeKnown;
    final colors = Theme.of(context).colorScheme;
    return _panel(
      context,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          _castAction(
            context,
            icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            label: _muted ? tr('取消静音') : tr('静音'),
            onPressed: enabled ? () => unawaited(_setMute(!_muted)) : null,
          ),
          if (known)
            _castAction(
              context,
              icon: Icons.remove_rounded,
              label: tr('降低音量'),
              onPressed: () => _queueVolume(_volume - 5, flush: true),
            ),
          Expanded(
            child: known
                ? Slider(
                    value: _volume.toDouble(),
                    min: 0,
                    max: 100,
                    label: '$_volume%',
                    onChanged: (value) => _queueVolume(value.round()),
                    onChangeEnd: (value) =>
                        _queueVolume(value.round(), flush: true),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      _canVolume ? tr('暂时无法读取设备音量') : tr('设备不支持音量控制'),
                      style: AppDesign.of(
                        context,
                      ).meta.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ),
          ),
          if (known)
            _castAction(
              context,
              icon: Icons.add_rounded,
              label: tr('提高音量'),
              onPressed: () => _queueVolume(_volume + 5, flush: true),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              _volumeKnown ? '$_volume%' : '—',
              style: AppDesign.of(context).meta.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _exit() async {
    if (_leaving) return;
    _save();
    setState(() {
      _leaving = true;
      _playVersion++;
    });
    _timer?.cancel();
    _volumeTimer?.cancel();
    _pendingVolume = null;
    _syncMedia();
    final navigator = Navigator.of(context);
    try {
      await _pending.timeout(const Duration(milliseconds: 1500));
    } catch (_) {}
    try {
      await _session.repository
          .castControl('stop')
          .timeout(const Duration(milliseconds: 1500));
    } catch (_) {}
    if (mounted) navigator.pop((_syncedIndex, _syncedPosition));
  }

  String get _label {
    if (_leaving) return tr('正在结束投屏…');
    if (_busy) return tr('正在连接「{0}」…', [_device.name]);
    if (!_started) return _state == 'stopped' ? tr('已停止') : tr('投屏没有成功');
    return switch (_state) {
      'playing' => tr('正在播放'),
      'paused' => tr('已暂停'),
      'loading' => tr('电视正在加载…'),
      _ => tr('已停止'),
    };
  }

  Widget _information(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final enabled = !_leaving;
    return _panel(
      context,
      child: Column(
        spacing: 16,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 72,
                  height: 104,
                  child: CoverImage(
                    drama: _session.detail.drama,
                    repository: _session.repository,
                    placeholder: ColoredBox(
                      color: colors.surfaceContainerHighest,
                      child: Icon(
                        Icons.movie_outlined,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Row(
                      spacing: 6,
                      children: [
                        Icon(
                          Icons.cast_connected_rounded,
                          size: 18,
                          color: colors.primary,
                        ),
                        Expanded(
                          child: Text(
                            _device.name,
                            style: design.meta,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    Semantics(
                      header: true,
                      child: Text(
                        _session.detail.drama.title,
                        style: design.sectionTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      _episodes[_index].title,
                      style: design.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _label,
                      style: design.meta.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _castAction(
                context,
                icon: Icons.list_rounded,
                label: tr('选集'),
                text: true,
                onPressed: enabled ? _chooseEpisode : null,
              ),
              _castAction(
                context,
                icon: Icons.cast_rounded,
                label: tr('切换设备'),
                text: true,
                onPressed: enabled ? _switchDevice : null,
              ),
            ],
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
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: playerTheme(context),
    child: Builder(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final design = AppDesign.of(context);
        final cine = isAndroidUi(context);
        final active = _started && !_busy && !_leaving;
        final seekable = active && _duration > 0;
        final max = _duration > 0 ? _duration : 1.0;
        final shown = (_drag ?? _position).clamp(0.0, max);
        final clock =
            '${formatClock(Duration(milliseconds: (shown * 1000).round()))} / ${formatClock(Duration(milliseconds: (_duration * 1000).round()))}';
        final guidance = Platform.isAndroid
            ? tr('投屏期间可以切到后台或熄屏，但不要从最近任务里划掉应用：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。')
            : tr('投屏期间请保持应用运行：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。');
        final playing = _state == 'playing';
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
            body: DecoratedBox(
              decoration: BoxDecoration(
                color: cine ? null : colors.surface,
                gradient: cine
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          colors.primaryContainer.withValues(alpha: .44),
                          design.canvas,
                          Colors.black,
                        ],
                        stops: const [0, .55, 1],
                      )
                    : null,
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
                          _information(context),
                          _volumeControls(context),
                          _panel(
                            context,
                            padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                            child: Column(
                              spacing: 8,
                              children: [
                                Slider(
                                  value: shown,
                                  max: max,
                                  semanticFormatterCallback: (value) =>
                                      formatClock(
                                        Duration(
                                          milliseconds: (value * 1000).round(),
                                        ),
                                      ),
                                  onChanged: seekable
                                      ? (value) => setState(() => _drag = value)
                                      : null,
                                  onChangeEnd: seekable ? _seekTo : null,
                                ),
                                Text(
                                  clock,
                                  style: design.meta.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                LayoutBuilder(
                                  builder: (context, constraints) =>
                                      SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            minWidth: constraints.maxWidth,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            spacing: 4,
                                            children: [
                                              _castAction(
                                                context,
                                                icon:
                                                    Icons.skip_previous_rounded,
                                                label: tr('上一集'),
                                                onPressed:
                                                    !_busy &&
                                                        !_leaving &&
                                                        _index > 0
                                                    ? () => _play(_index - 1)
                                                    : null,
                                              ),
                                              _castAction(
                                                context,
                                                icon: Icons.replay_rounded,
                                                caption: '15s',
                                                label: tr('快退 15 秒'),
                                                onPressed: seekable
                                                    ? () => _seekTo(
                                                        _position - 15,
                                                      )
                                                    : null,
                                              ),
                                              if (_started || _busy)
                                                _castAction(
                                                  context,
                                                  icon: playing
                                                      ? Icons.pause_rounded
                                                      : Icons
                                                            .play_arrow_rounded,
                                                  label: playing
                                                      ? tr('暂停')
                                                      : tr('播放'),
                                                  emphasized: true,
                                                  onPressed: active
                                                      ? () => _setPlaying(
                                                          !playing,
                                                        )
                                                      : null,
                                                )
                                              else
                                                _castAction(
                                                  context,
                                                  icon: Icons.refresh_rounded,
                                                  label: tr('重试'),
                                                  emphasized: true,
                                                  onPressed: _leaving
                                                      ? null
                                                      : _retry,
                                                ),
                                              _castAction(
                                                context,
                                                icon: Icons.forward_rounded,
                                                caption: '15s',
                                                label: tr('快进 15 秒'),
                                                onPressed: seekable
                                                    ? () => _seekTo(
                                                        _position + 15,
                                                      )
                                                    : null,
                                              ),
                                              _castAction(
                                                context,
                                                icon: Icons.skip_next_rounded,
                                                label: tr('下一集'),
                                                onPressed:
                                                    !_busy &&
                                                        !_leaving &&
                                                        _index + 1 <
                                                            _episodes.length
                                                    ? () => _play(_index + 1)
                                                    : null,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                ),
                                _castAction(
                                  context,
                                  icon: Icons.stop_circle_outlined,
                                  label: tr('结束投屏'),
                                  text: true,
                                  onPressed: _leaving ? null : _exit,
                                ),
                              ],
                            ),
                          ),
                          Text(
                            guidance,
                            textAlign: TextAlign.center,
                            style: design.meta.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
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
}

class _CastEpisodeSheet extends StatelessWidget {
  const _CastEpisodeSheet({
    required this.episodes,
    required this.current,
    required this.onPick,
  });

  final List<Episode> episodes;
  final int current;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final cine = isAndroidUi(context);
    final subtitle = tr('共 {0} 集', [episodes.length]);
    final design = AppDesign.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cine)
          AndroidPlayerHeader(
            title: tr('选集'),
            subtitle: subtitle,
            onClose: () => Navigator.pop(context),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(tr('选集'), style: design.sectionTitle),
                        Text(subtitle, style: design.meta),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: tr('关闭'),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: EpisodeGrid(
            episodes: episodes,
            current: current,
            selecting: false,
            selected: const {},
            cineGlass: cine,
            touch: true,
            onSelectionChanged: () {},
            onPick: onPick,
          ),
        ),
      ],
    );
  }
}
