import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../cast_session.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../components/cine_cards.dart';
import '../components/cine_pressable.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import 'episode_grid.dart';
import 'playback_sheets.dart';
import 'player_chrome.dart';
import 'player_progress.dart';
import 'player_surface.dart' show formatClock;

bool get castSupported => true;

bool _startingCast = false;
bool _castPageOpen = false;

String castPlaybackLabel(CastSessionController controller) {
  if (controller.leaving) return tr('正在结束投屏…');
  if (controller.error != null) return tr('投屏没有成功');
  if (controller.busy) return tr('正在连接「{0}」…', [controller.device.name]);
  return switch (controller.state) {
    'playing' => tr('正在播放'),
    'paused' => tr('已暂停'),
    'loading' => tr('电视正在加载…'),
    _ => tr('已停止'),
  };
}

Future<(int, double)?> showCastSessionPage(
  BuildContext context,
  CastSessionController controller,
) async {
  if (_castPageOpen || !controller.active || controller.leaving) return null;
  _castPageOpen = true;
  controller.setMinimized(false);
  try {
    return await Navigator.of(context, rootNavigator: true).push<(int, double)>(
      MaterialPageRoute(builder: (_) => CastPage(controller: controller)),
    );
  } finally {
    _castPageOpen = false;
    if (controller.active && !controller.leaving) controller.setMinimized(true);
  }
}

Future<void> startCast(BuildContext context, PlaybackSession session) async {
  if (_startingCast) return;
  final scope = AppScope.of(context);
  final controller = scope.castSession;
  if (controller == null) return;
  _startingCast = true;
  final owner = ModalRoute.of(context);
  final catalog = session.detail;
  session.pause();
  final navigator = Navigator.of(context, rootNavigator: true);
  try {
    final device = await _pickCastDevice(
      context,
      session.repository,
      session.store,
    );
    if (device == null ||
        !context.mounted ||
        owner?.isCurrent == false ||
        !session.usable ||
        session.exiting ||
        !sameEpisodeCatalog(catalog, session.detail)) {
      return;
    }
    final repository = session.repository;
    final store = session.store;
    final detail = session.detail;
    final index = session.index;
    final position = session.currentPosition;
    final duration = session.player.state.duration.inMilliseconds / 1000;
    final quality = session.quality;
    final qualities = session.qualities;
    final routeIndex = session.routeIndex;
    final routeCount = session.routeCount;
    final incognito = session.incognito;
    final sleepAtEpisodeEnd = session.sleepAtEpisodeEnd;
    final profileEpoch = store.profileEpoch;
    final dramaId = detail.drama.id;
    scope.backgroundPlayback?.stop();
    final ready = Completer<void>();
    void changed() {
      if (controller.active && !controller.leaving && !ready.isCompleted) {
        ready.complete();
      }
    }

    controller.addListener(changed);
    Object? startError;
    try {
      final starting = controller.start(
        repository: repository,
        store: store,
        detail: detail,
        device: device,
        index: index,
        position: position,
        duration: duration,
        quality: quality,
        qualities: qualities,
        routeIndex: routeIndex,
        routeCount: routeCount,
        incognito: incognito,
        sleepAtEpisodeEnd: sleepAtEpisodeEnd,
        onEnded: (finalIndex, finalPosition) {
          if (!session.usable ||
              session.exiting ||
              store.locked ||
              store.profileEpoch != profileEpoch ||
              session.detail.drama.id != dramaId ||
              !sameEpisodeCatalog(catalog, session.detail)) {
            return;
          }
          if (finalIndex != session.index ||
              (finalPosition - session.currentPosition).abs() > 2) {
            unawaited(
              session.play(
                finalIndex,
                position: finalPosition,
                playWhenReady: false,
              ),
            );
          }
        },
      );
      unawaited(
        starting.then<void>(
          (_) {
            if (!ready.isCompleted) ready.complete();
          },
          onError: (Object error, StackTrace _) {
            startError = error;
            if (!ready.isCompleted) ready.complete();
          },
        ),
      );
      await ready.future;
    } finally {
      controller.removeListener(changed);
    }
    if (startError != null) throw startError!;
    if (!controller.active || controller.leaving) return;
    if (!navigator.mounted || !context.mounted) {
      controller.setMinimized(true);
      return;
    }
    await showCastSessionPage(navigator.context, controller);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('$error')));
    }
  } finally {
    _startingCast = false;
  }
}

Future<CastDevice?> _pickCastDevice(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
) async {
  CastDevice? picked;
  await showPlayerSheet(
    context,
    (context) => _CastDevices(
      repository: repository,
      store: store,
      onPick: (device) {
        final route = ModalRoute.of(context);
        if (picked != null || route == null || !route.isCurrent) return;
        picked = device;
        route.navigator!.pop();
      },
    ),
  );
  return picked;
}

bool _sameDevice(CastDevice a, CastDevice b) {
  final aUdn = normalizeCastUdn(a.udn);
  return a.id == b.id || aUdn.isNotEmpty && aUdn == normalizeCastUdn(b.udn);
}

typedef _DeviceRow = ({CastDevice device, SavedCastDevice? saved});

class _CastDevices extends StatefulWidget {
  const _CastDevices({
    required this.repository,
    required this.store,
    required this.onPick,
  });
  final AppRepository repository;
  final LocalStore store;
  final ValueChanged<CastDevice> onPick;

  @override
  State<_CastDevices> createState() => _CastDevicesState();
}

class _CastDevicesState extends State<_CastDevices> {
  late List<SavedCastDevice> _saved = widget.store.savedCastDevices;
  final _live = <CastDevice>[];
  final _probes = <String, Future<CastDevice>>{};
  final _probeErrors = <String>{};
  Future<void>? _discoveryReady;
  Timer? _pollTimer;
  int _searchVersion = 0;
  int _manualGeneration = 0;
  bool _searching = false;
  bool _polling = false;
  bool _adding = false;
  bool _manualDialogOpen = false;
  String? _connecting;
  String? _error;

  bool get _locked => _adding || _connecting != null;

  List<_DeviceRow> get _rows {
    final rows = <_DeviceRow>[
      for (final saved in _saved) (device: saved.toCastDevice(), saved: saved),
    ];
    for (final device in _live) {
      final index = rows.indexWhere((row) => _sameDevice(row.device, device));
      if (index < 0) {
        rows.add((device: device, saved: null));
      } else {
        rows[index] = (device: device, saved: rows[index].saved);
      }
    }
    return rows;
  }

  @override
  void initState() {
    super.initState();
    _search();
  }

  void _mergeLive(CastDevice device) {
    final index = _live.indexWhere((entry) => _sameDevice(entry, device));
    if (index < 0) {
      _live.add(device);
    } else {
      _live[index] = device;
    }
  }

  void _search() {
    if (_searching || _locked) return;
    final version = ++_searchVersion;
    setState(() {
      _searching = true;
      _live.clear();
      _probeErrors.clear();
      _probes.clear();
      _error = null;
    });
    _discoveryReady = _beginDiscovery(version);
    for (final device in _saved) {
      unawaited(
        _probe(
          device.toCastDevice(),
          version,
        ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
    }
  }

  Future<void> _beginDiscovery(int version) async {
    try {
      await AppDevice.setCastMulticastLock(true);
      if (!mounted || version != _searchVersion) return;
      await widget.repository.castDiscoverStart();
      if (!mounted || version != _searchVersion) {
        await widget.repository.castDiscoverStop();
        await AppDevice.setCastMulticastLock(false);
        return;
      }
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(_poll(version)),
      );
      unawaited(_poll(version));
    } catch (error) {
      if (mounted && version == _searchVersion) {
        _finishSearch();
        unawaited(
          widget.repository.castDiscoverStop().catchError((Object _) {}),
        );
        setState(() => _error = '$error');
      }
    }
  }

  Future<CastDevice> _probe(CastDevice device, int version) =>
      _probes[device.id] ??= _runProbe(device, version);

  Future<CastDevice> _runProbe(CastDevice device, int version) async {
    try {
      await _discoveryReady;
      if (!mounted || version != _searchVersion) return device;
      final fresh = await widget.repository.castProbeDevice(device.id);
      if (mounted && version == _searchVersion) {
        setState(() {
          _mergeLive(fresh);
          _probeErrors.remove(device.id);
        });
      }
      return fresh;
    } catch (_) {
      if (mounted && version == _searchVersion) {
        setState(() => _probeErrors.add(device.id));
      }
      rethrow;
    } finally {
      if (mounted && version == _searchVersion) {
        _probes.remove(device.id);
        setState(() {});
      }
    }
  }

  void _finishSearch() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _searching = false;
    unawaited(AppDevice.setCastMulticastLock(false));
  }

  Future<void> _poll(int version) async {
    if (!mounted || !_searching || _polling || version != _searchVersion) {
      return;
    }
    _polling = true;
    try {
      final result = await widget.repository.castDiscoverPoll();
      if (!mounted || version != _searchVersion) return;
      setState(() {
        for (final device in result.items) {
          _mergeLive(device);
        }
        if (!result.searching) _finishSearch();
      });
    } catch (error) {
      if (mounted && version == _searchVersion) {
        _finishSearch();
        unawaited(
          widget.repository.castDiscoverStop().catchError((Object _) {}),
        );
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _close() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    _manualGeneration++;
    _searchVersion++;
    _finishSearch();
    route.navigator!.pop();
  }

  void _pick(CastDevice device) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _manualGeneration++;
    _searchVersion++;
    _finishSearch();
    widget.onPick(device);
  }

  Future<void> _select(_DeviceRow row) async {
    final route = ModalRoute.of(context);
    if (_locked || route == null || !route.isCurrent) return;
    final version = _searchVersion;
    setState(() {
      _connecting = row.device.id;
      _error = null;
    });
    try {
      final registered = _live
          .where((device) => _sameDevice(device, row.device))
          .firstOrNull;
      final device = registered ?? await _probe(row.device, version);
      if (!mounted || !route.isCurrent) return;
      await widget.store.rememberCastDevice(
        device,
        manual: row.saved?.manual ?? false,
      );
      if (mounted && route.isCurrent) _pick(device);
    } catch (error) {
      if (mounted) {
        setState(() => _error = tr('设备暂时无法连接，请检查电视和局域网后重试：{0}', ['$error']));
      }
    } finally {
      if (mounted) setState(() => _connecting = null);
    }
  }

  Future<void> _remove(SavedCastDevice device) async {
    if (_locked) return;
    try {
      await widget.store.removeSavedCastDevice(device.id);
      if (mounted) setState(() => _saved = widget.store.savedCastDevices);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _manual() async {
    final route = ModalRoute.of(context);
    if (_locked || _manualDialogOpen || route == null || !route.isCurrent) {
      return;
    }
    final generation = ++_manualGeneration;
    _manualDialogOpen = true;
    var input = '';
    try {
      final address = await showPlayerDialog<String>(
        context: context,
        builder: (context) {
          final dialog = ModalRoute.of(context)!;
          void close([String? value]) {
            if (dialog.isCurrent) dialog.navigator!.pop(value);
          }

          void submit() {
            final value = input.trim();
            if (value.isEmpty) return;
            close(value);
          }

          return playerDialog(
            context,
            title: tr('手动输入设备'),
            content: TextField(
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(hintText: tr('输入电视 IP 或设备描述地址')),
              onChanged: (value) => input = value,
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(onPressed: close, child: Text(tr('取消'))),
              FilledButton(onPressed: submit, child: Text(tr('连接'))),
            ],
          );
        },
      );
      if (!mounted ||
          generation != _manualGeneration ||
          !route.isCurrent ||
          address == null ||
          address.trim().isEmpty) {
        return;
      }
      setState(() {
        _adding = true;
        _error = null;
      });
      await _discoveryReady;
      final device = await widget.repository.castAddDevice(address);
      await widget.store.rememberCastDevice(device, manual: true);
      if (mounted && generation == _manualGeneration && route.isCurrent) {
        _pick(device);
      }
    } catch (error) {
      if (mounted && generation == _manualGeneration && route.isCurrent) {
        setState(() => _error = '$error');
      }
    } finally {
      _manualDialogOpen = false;
      if (mounted && generation == _manualGeneration) {
        setState(() => _adding = false);
      }
    }
  }

  @override
  void dispose() {
    _manualGeneration++;
    _searchVersion++;
    _finishSearch();
    unawaited(widget.repository.castDiscoverStop().catchError((Object _) {}));
    super.dispose();
  }

  Widget _deviceTile(BuildContext context, _DeviceRow row) {
    final device = row.device;
    final registered = _live.any((entry) => _sameDevice(entry, device));
    final probing = _probes.containsKey(device.id);
    final connecting = _connecting == device.id;
    final host = Uri.tryParse(device.id)?.host;
    final subtitle = [
      if (row.saved case final saved?) saved.manual ? tr('手动添加') : tr('最近使用'),
      if (host != null && host.isNotEmpty) host,
      if (!registered && _probeErrors.contains(device.id)) tr('暂时离线，点击重试'),
      if (probing) tr('正在检测…'),
    ].join(' · ');
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PlayerGlass(
        child: Row(
          children: [
            Expanded(
              child: CinePressable(
                expand: true,
                semanticLabel: [
                  device.name,
                  if (subtitle.isNotEmpty) subtitle,
                ].join(' · '),
                haptic: CineHaptic.selection,
                borderRadius: playerPanelRadius,
                onTap: _locked ? null : () => unawaited(_select(row)),
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    14,
                    12,
                    row.saved == null ? 14 : 6,
                    12,
                  ),
                  child: Row(
                    spacing: 12,
                    children: [
                      connecting
                          ? SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colors.primaryFixedDim,
                              ),
                            )
                          : Icon(
                              registered
                                  ? Icons.cast_connected_rounded
                                  : Icons.tv_rounded,
                              color: registered
                                  ? colors.primaryFixedDim
                                  : Colors.white,
                            ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          spacing: 2,
                          children: [
                            Text(
                              device.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: playerStatusStyle,
                            ),
                            if (subtitle.isNotEmpty)
                              Text(
                                subtitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: design.meta.copyWith(color: playerMuted),
                              ),
                          ],
                        ),
                      ),
                      if (row.saved == null)
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: playerMuted,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (row.saved case final saved?)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 4),
                child: PlayerAction(
                  icon: Icons.delete_outline_rounded,
                  label: tr('移除已保存设备'),
                  glass: false,
                  onPressed: _locked ? null : () => unawaited(_remove(saved)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final design = AppDesign.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlayerHeader(
          title: tr('选择投屏设备'),
          onClose: _close,
          actions: [
            PlayerAction(
              icon: Icons.refresh_rounded,
              label: tr('重新搜索'),
              glass: false,
              onPressed: _searching || _locked ? null : _search,
            ),
          ],
        ),
        PlayerAction(
          icon: Icons.dns_outlined,
          text: tr('手动输入设备'),
          label: tr('手动输入设备'),
          glass: false,
          onPressed: _locked ? null : _manual,
        ),
        if (_searching || _adding) const LinearProgressIndicator(minHeight: 2),
        if (Platform.isIOS)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: CinePressable(
              expand: true,
              semanticLabel: '${tr('AirPlay 隔空播放')} · ${tr('打开系统投屏设备选择器')}',
              haptic: CineHaptic.selection,
              borderRadius: playerPanelRadius,
              onTap: () => unawaited(AppDevice.showAirPlayPicker()),
              child: PlayerGlass(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  spacing: 12,
                  children: [
                    const Icon(Icons.airplay_rounded, color: Colors.white),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        spacing: 2,
                        children: [
                          Text(tr('AirPlay 隔空播放'), style: playerStatusStyle),
                          Text(
                            tr('打开系统投屏设备选择器'),
                            style: design.meta.copyWith(color: playerMuted),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: playerMuted),
                  ],
                ),
              ),
            ),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: design.meta.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _searching
                          ? tr('正在搜索投屏设备…')
                          : tr(
                              '没有找到可投屏的设备。\n请确认电视或盒子已开机，并且和本机连着同一个 Wi-Fi，然后重新搜索。',
                            ),
                      textAlign: TextAlign.center,
                      style: design.body.copyWith(color: playerMuted),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  children: [for (final row in rows) _deviceTile(context, row)],
                ),
        ),
      ],
    );
  }
}

class CastPage extends StatefulWidget {
  const CastPage({super.key, required this.controller});
  final CastSessionController controller;

  @override
  State<CastPage> createState() => _CastPageState();
}

class _CastPageState extends State<CastPage> {
  CastSessionController get _cast => widget.controller;
  (String, int)? _trackKey;
  double? _drag;
  bool _choosing = false;
  bool _ending = false;
  bool _requestingBattery = false;
  bool _savingKeepAlive = false;
  bool _closing = false;
  String? _uiError;

  bool get _enabled =>
      _cast.active && !_cast.busy && !_cast.leaving && !_ending;

  (String, int)? get _currentTrackKey =>
      _cast.active ? (_cast.device.id, _cast.index) : null;

  @override
  void initState() {
    super.initState();
    _trackKey = _currentTrackKey;
    _cast.addListener(_changed);
  }

  @override
  void didUpdateWidget(CastPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      _trackKey = _currentTrackKey;
      _drag = null;
      _uiError = null;
      _cast.addListener(_changed);
    }
  }

  void _changed() {
    if (!mounted) return;
    final nextTrack = _currentTrackKey;
    if (nextTrack != _trackKey) {
      _trackKey = nextTrack;
      _drag = null;
      _uiError = null;
    } else if (!_cast.active || _cast.busy || !_cast.started) {
      _drag = null;
      if (_cast.busy) _uiError = null;
    }
    setState(() {});
    if (!_cast.active && !_ending && !_closing) {
      _closing = true;
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || route == null || !route.isActive) return;
        final navigator = route.navigator!;
        navigator.popUntil((entry) => entry == route || entry.isFirst);
        if (route.isCurrent) navigator.pop();
      });
    }
  }

  @override
  void dispose() {
    _cast.removeListener(_changed);
    super.dispose();
  }

  void _minimize() {
    final route = ModalRoute.of(context);
    if (_ending || _cast.leaving || route == null || !route.isCurrent) return;
    _cast.setMinimized(true);
    route.navigator!.pop();
  }

  Future<void> _end() async {
    final route = ModalRoute.of(context);
    if (_ending || _cast.leaving || route == null || !route.isCurrent) return;
    setState(() => _ending = true);
    final progress = await _cast.stop();
    if (!mounted || !route.isActive) return;
    if (route.isCurrent) {
      route.navigator!.pop((progress.index, progress.position));
    } else {
      route.navigator!.removeRoute(route);
    }
  }

  Future<void> _chooseEpisode() async {
    final route = ModalRoute.of(context);
    if (!_enabled || _choosing || route == null || !route.isCurrent) return;
    _choosing = true;
    final episodes = _cast.detail.episodes;
    final current = _cast.index;
    int? picked;
    try {
      await showPlayerSheet(
        context,
        (context) => _CastEpisodeSheet(
          episodes: episodes,
          current: current,
          onPick: (index) {
            if (ModalRoute.of(context)?.isCurrent != true) return;
            picked = index;
            Navigator.pop(context);
          },
        ),
      );
      if (mounted &&
          route.isCurrent &&
          _cast.active &&
          !_cast.leaving &&
          picked != null) {
        await _cast.playEpisode(picked!, force: true);
      }
    } finally {
      _choosing = false;
    }
  }

  Future<void> _switchDevice() async {
    final route = ModalRoute.of(context);
    if (!_enabled || _choosing || route == null || !route.isCurrent) return;
    _choosing = true;
    try {
      final device = await _pickCastDevice(
        context,
        _cast.repository,
        _cast.store,
      );
      if (mounted &&
          route.isCurrent &&
          _cast.active &&
          !_cast.leaving &&
          device != null) {
        await _cast.switchDevice(device);
      }
    } finally {
      _choosing = false;
    }
  }

  Future<void> _choose<T>({
    required String title,
    required T current,
    required List<({T value, String label, String? subtitle})> options,
    required Future<void> Function(T) apply,
  }) async {
    final route = ModalRoute.of(context);
    if (!_enabled || _choosing || route == null || !route.isCurrent) return;
    _choosing = true;
    T? picked;
    try {
      await showPlayerSheet(
        context,
        (context) => _CastChoiceSheet<T>(
          title: title,
          current: current,
          options: options,
          onPick: (value) {
            if (ModalRoute.of(context)?.isCurrent != true) return;
            picked = value;
            Navigator.pop(context);
          },
        ),
        fitContent: true,
      );
      if (mounted &&
          route.isCurrent &&
          _cast.active &&
          !_cast.leaving &&
          picked != null) {
        await apply(picked as T);
      }
    } finally {
      _choosing = false;
    }
  }

  String _modeLabel(String mode) => switch (mode) {
    'relay' => tr('强制本机中转'),
    'direct' => tr('仅直连'),
    _ => tr('自动优先直连'),
  };

  Future<void> _chooseMode() => _choose<String>(
    title: tr('传输策略'),
    current: _cast.relayMode,
    options: [
      (value: 'auto', label: tr('自动优先直连'), subtitle: tr('优先让电视直连，失败时自动改为本机中转')),
      (
        value: 'relay',
        label: tr('强制本机中转'),
        subtitle: tr('由本机转发视频，兼容需要请求头或解密的视频'),
      ),
      (value: 'direct', label: tr('仅直连'), subtitle: tr('仅让电视直接获取视频，不使用本机中转')),
    ],
    apply: _cast.setRelayMode,
  );

  bool get _skips {
    final preferences = _cast.store.playbackPreferences;
    if (!preferences.autoSkip) return false;
    final drama = _cast.detail.drama;
    final episode = _cast.currentEpisode;
    final rule =
        preferences.skipRules[episodeSkipKey(drama, episode)] ??
        preferences.skipRules[jsonEncode([drama.source, drama.id])];
    if (rule != null) return !rule.isEmpty;
    if (episode.audio) return false;
    bool valid(Object? value) => value is int && value > 0 && value <= 180;
    return valid(episode.raw['introSeconds']) ||
        valid(episode.raw['outroSeconds']);
  }

  Future<void> _requestBattery() async {
    if (_requestingBattery || !_cast.active) return;
    setState(() {
      _requestingBattery = true;
      _uiError = null;
    });
    final opened = await AppDevice.requestIgnoreBatteryOptimizations();
    await _cast.refreshBatteryOptimization();
    if (mounted) {
      setState(() {
        _requestingBattery = false;
        if (!opened) _uiError = tr('无法打开电池设置，请在系统设置中将本应用设为无限制');
      });
    }
  }

  Future<void> _setKeepAlive(bool enabled) async {
    if (_savingKeepAlive || !_cast.active) return;
    setState(() {
      _savingKeepAlive = true;
      _uiError = null;
    });
    try {
      await _cast.store.setCastKeepAliveAudio(enabled);
    } catch (error) {
      if (mounted) setState(() => _uiError = '$error');
    } finally {
      if (mounted) setState(() => _savingKeepAlive = false);
    }
  }

  Widget _information(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return PlayerGlass(
      padding: const EdgeInsets.all(20),
      child: Column(
        spacing: 16,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(CineRadius.radiusPoster),
                  border: Border.all(color: design.posterRim),
                ),
                child: SizedBox(
                  width: 72,
                  height: 104,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      CineRadius.radiusPoster,
                    ),
                    child: CoverImage(
                      drama: _cast.detail.drama,
                      repository: _cast.repository,
                      placeholder: const Center(
                        child: Icon(Icons.movie_outlined),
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
                          color: colors.primaryFixedDim,
                        ),
                        Expanded(
                          child: Text(
                            _cast.device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: design.meta.copyWith(color: playerMuted),
                          ),
                        ),
                      ],
                    ),
                    Semantics(
                      header: true,
                      child: Text(
                        _cast.detail.drama.title,
                        style: design.sectionTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      _cast.currentEpisode.label,
                      style: design.body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      castPlaybackLabel(_cast),
                      style: playerStatusStyle.copyWith(color: playerMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              CineBadge(
                icon: _cast.activeMode == 'direct'
                    ? Icons.wifi_rounded
                    : Icons.phone_android_rounded,
                label: _cast.activeMode == 'direct' ? tr('电视直连') : tr('本机中转'),
                tone: _cast.activeMode == 'direct'
                    ? CineBadgeTone.accent
                    : CineBadgeTone.source,
              ),
              if (_skips)
                CineBadge(
                  icon: Icons.skip_next_rounded,
                  label: tr('已启用跳过片头/片尾'),
                ),
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              PlayerAction(
                icon: Icons.list_rounded,
                label: tr('选集'),
                text: tr('选集'),
                onPressed: _enabled ? _chooseEpisode : null,
              ),
              PlayerAction(
                icon: Icons.cast_rounded,
                label: tr('切换设备'),
                text: tr('切换设备'),
                onPressed: _enabled ? _switchDevice : null,
              ),
              PlayerAction(
                icon: Icons.swap_calls_rounded,
                label: _modeLabel(_cast.relayMode),
                text: _modeLabel(_cast.relayMode),
                onPressed: _enabled ? _chooseMode : null,
              ),
              if (_cast.qualities.length > 1)
                PlayerAction(
                  icon: Icons.high_quality_outlined,
                  label: tr('清晰度'),
                  text: _cast.quality == 0 ? tr('自动') : '${_cast.quality}P',
                  onPressed: _enabled
                      ? () => _choose<int>(
                          title: tr('清晰度'),
                          current: _cast.quality,
                          options: [
                            for (final quality in {0, ..._cast.qualities})
                              (
                                value: quality,
                                label: quality == 0 ? tr('自动') : '${quality}P',
                                subtitle: null,
                              ),
                          ],
                          apply: _cast.setQuality,
                        )
                      : null,
                ),
              if (_cast.routeCount > 1)
                PlayerAction(
                  icon: Icons.alt_route_rounded,
                  label: tr('线路'),
                  text: tr('线路 {0}', [_cast.routeIndex + 1]),
                  onPressed: _enabled
                      ? () => _choose<int>(
                          title: tr('线路'),
                          current: _cast.routeIndex,
                          options: [
                            for (
                              var route = 0;
                              route < _cast.routeCount;
                              route++
                            )
                              (
                                value: route,
                                label: tr('线路 {0}', [route + 1]),
                                subtitle: null,
                              ),
                          ],
                          apply: _cast.setRoute,
                        )
                      : null,
                ),
            ],
          ),
          if (_cast.error ?? _uiError case final error?)
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                textAlign: TextAlign.center,
                style: design.meta.copyWith(color: colors.error),
              ),
            ),
        ],
      ),
    );
  }

  Widget _volumeControls(BuildContext context) {
    final enabled = _enabled && _cast.started && _cast.canVolume;
    final known = enabled && _cast.volumeKnown;
    final design = AppDesign.of(context);
    return PlayerGlass(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          PlayerAction(
            icon: _cast.muted
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
            label: _cast.muted ? tr('取消静音') : tr('静音'),
            glass: false,
            onPressed: enabled
                ? () => unawaited(_cast.setMute(!_cast.muted))
                : null,
          ),
          if (known)
            PlayerAction(
              icon: Icons.remove_rounded,
              label: tr('降低音量'),
              glass: false,
              onPressed: () => _cast.queueVolume(_cast.volume - 5, flush: true),
            ),
          Expanded(
            child: known
                ? Slider(
                    value: _cast.volume.toDouble(),
                    max: 100,
                    label: '${_cast.volume}%',
                    onChanged: (value) => _cast.queueVolume(value.round()),
                    onChangeEnd: (value) =>
                        _cast.queueVolume(value.round(), flush: true),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      _cast.canVolume ? tr('暂时无法读取设备音量') : tr('设备不支持音量控制'),
                      style: design.meta.copyWith(color: playerMuted),
                    ),
                  ),
          ),
          if (known)
            PlayerAction(
              icon: Icons.add_rounded,
              label: tr('提高音量'),
              glass: false,
              onPressed: () => _cast.queueVolume(_cast.volume + 5, flush: true),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              _cast.volumeKnown ? '${_cast.volume}%' : '—',
              style: design.meta.copyWith(color: playerMuted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _protection(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return PlayerGlass(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _cast.batteryOptimizationIgnored
                  ? Icons.battery_charging_full_rounded
                  : Icons.battery_alert_rounded,
              color: _cast.batteryOptimizationIgnored
                  ? design.updateGreen
                  : colors.primaryFixedDim,
            ),
            title: Text(
              _cast.batteryOptimizationIgnored
                  ? tr('后台保活已就绪')
                  : tr('建议允许后台无限制运行'),
              style: design.cardTitle,
            ),
            subtitle: Text(
              _cast.batteryOptimizationIgnored
                  ? tr('已忽略电池优化，投屏时仍请保持应用运行')
                  : tr('为减少熄屏断流，请将本应用的电池用量设为“无限制”'),
              style: design.meta.copyWith(color: playerMuted),
            ),
          ),
          if (!_cast.batteryOptimizationIgnored)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: PlayerAction(
                  icon: Icons.battery_saver_rounded,
                  label: tr('前往电池设置'),
                  text: tr('前往电池设置'),
                  onPressed: _requestingBattery || _cast.leaving
                      ? null
                      : _requestBattery,
                ),
              ),
            ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('熄屏静音保活'), style: design.cardTitle),
            subtitle: Text(
              tr('仅本机中转时生效，使用静音音轨减少系统熄屏冻结网络，不会播放声音'),
              style: design.meta.copyWith(color: playerMuted),
            ),
            value: _cast.store.castKeepAliveAudio,
            onChanged: _savingKeepAlive || _cast.leaving ? null : _setKeepAlive,
          ),
        ],
      ),
    );
  }

  Widget _transportControls(BuildContext context) {
    final seekable = _enabled && _cast.started && _cast.duration > 0;
    final max = _cast.duration > 0 ? _cast.duration : 1.0;
    final shown = (_drag ?? _cast.position).clamp(0.0, max);
    final playing = _cast.state == 'playing';
    final failed = _cast.error != null || !_cast.started;
    final slider = Slider(
      key: ValueKey((_cast.device.id, _cast.index)),
      value: shown,
      max: max,
      semanticFormatterCallback: (value) =>
          formatClock(Duration(milliseconds: (value * 1000).round())),
      onChanged: seekable ? (value) => setState(() => _drag = value) : null,
      onChangeEnd: seekable
          ? (value) {
              if (_drag == null) return;
              setState(() => _drag = null);
              unawaited(_cast.seekTo(value));
            }
          : null,
    );
    return PlayerGlass(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      child: Column(
        spacing: 12,
        children: [
          PlayerProgress(
            slider: slider,
            elapsed: formatClock(
              Duration(milliseconds: (shown * 1000).round()),
            ),
            total: formatClock(
              Duration(milliseconds: (_cast.duration * 1000).round()),
            ),
            dragging: _drag != null,
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                PlayerAction(
                  icon: Icons.skip_previous_rounded,
                  label: tr('上一集'),
                  iconSize: 22,
                  onPressed: _enabled && _cast.hasPrevious
                      ? () => unawaited(_cast.playEpisode(_cast.index - 1))
                      : null,
                ),
                PlayerAction(
                  icon: Icons.replay_rounded,
                  label: tr('快退 15 秒'),
                  caption: '15s',
                  iconSize: 20,
                  onPressed: seekable
                      ? () => unawaited(_cast.seekTo(_cast.position - 15))
                      : null,
                ),
                PlayerAction(
                  icon: failed
                      ? Icons.refresh_rounded
                      : playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  label: failed
                      ? tr('重试')
                      : playing
                      ? tr('暂停')
                      : tr('播放'),
                  size: 56,
                  iconSize: 28,
                  emphasized: _enabled,
                  onPressed: _enabled
                      ? () {
                          if (failed) {
                            unawaited(_cast.retry());
                          } else {
                            unawaited(_cast.togglePlaying());
                          }
                        }
                      : null,
                ),
                PlayerAction(
                  icon: Icons.forward_rounded,
                  label: tr('快进 15 秒'),
                  caption: '15s',
                  iconSize: 20,
                  onPressed: seekable
                      ? () => unawaited(_cast.seekTo(_cast.position + 15))
                      : null,
                ),
                PlayerAction(
                  icon: Icons.skip_next_rounded,
                  label: tr('下一集'),
                  iconSize: 22,
                  onPressed: _enabled && _cast.hasNext
                      ? () => unawaited(_cast.playEpisode(_cast.index + 1))
                      : null,
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.error.withValues(alpha: .45),
              ),
            ),
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(tr('结束投屏')),
            onPressed: _ending || _cast.leaving ? null : _end,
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
        final design = AppDesign.of(context);
        final colors = Theme.of(context).colorScheme;
        final active = _cast.active;
        final android =
            Theme.of(context).platform == TargetPlatform.android &&
            AppScope.formFactorOf(context) != FormFactor.television;
        return PopScope<(int, double)>(
          canPop: !_ending && !_cast.leaving,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop && !_ending && _cast.active) _cast.setMinimized(true);
          },
          child: Scaffold(
            appBar: AppBar(
              title: Text(tr('投屏')),
              leading: PlayerAction(
                icon: Icons.arrow_back_rounded,
                label: tr('收起投屏'),
                glass: false,
                onPressed: _ending || _cast.leaving ? null : _minimize,
              ),
            ),
            body: !active
                ? const SizedBox.shrink()
                : DecoratedBox(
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
                              maxWidth: AppLayoutWidth.readable,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 12,
                              children: [
                                _information(context),
                                if (_cast.vpnWarning)
                                  PlayerGlass(
                                    padding: const EdgeInsets.all(16),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      spacing: 10,
                                      children: [
                                        Icon(
                                          Icons.warning_amber_rounded,
                                          color: colors.error,
                                        ),
                                        Expanded(
                                          child: Text(
                                            tr(
                                              '局域网可能与 VPN 冲突：请关闭 VPN，或切换为电视直连后重试',
                                            ),
                                            style: design.body.copyWith(
                                              color: colors.error,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                _volumeControls(context),
                                _transportControls(context),
                                if (android) _protection(context),
                                Text(
                                  _cast.activeMode == 'direct'
                                      ? tr(
                                          '电视直接获取视频，本机仅负责遥控、自动连播和观看进度，请保持应用运行。',
                                        )
                                      : tr(
                                          '视频经本机中转，请保持应用运行。Android 熄屏投屏建议开启后台无限制与静音保活，不要划掉应用。',
                                        ),
                                  textAlign: TextAlign.center,
                                  style: design.meta.copyWith(
                                    color: playerMuted,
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

class _CastChoiceSheet<T> extends StatelessWidget {
  const _CastChoiceSheet({
    required this.title,
    required this.current,
    required this.options,
    required this.onPick,
  });

  final String title;
  final T current;
  final List<({T value, String label, String? subtitle})> options;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlayerHeader(
          title: title,
          onClose: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
        ),
        Flexible(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            itemCount: options.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final option = options[index];
              final selected = current == option.value;
              return CinePressable(
                expand: true,
                selected: selected,
                mutuallyExclusive: true,
                haptic: CineHaptic.selection,
                borderRadius: playerPanelRadius,
                onTap: () => onPick(option.value),
                child: PlayerGlass(
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.short),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: playerPanelRadius,
                      color: selected
                          ? colors.primaryFixedDim.withValues(alpha: .14)
                          : Colors.transparent,
                      border: selected
                          ? Border.all(color: colors.primaryFixedDim)
                          : null,
                    ),
                    child: Row(
                      spacing: 12,
                      children: [
                        Icon(
                          selected
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          color: selected
                              ? colors.primaryFixedDim
                              : playerMuted,
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            spacing: 2,
                            children: [
                              Text(
                                option.label,
                                style: playerStatusStyle.copyWith(
                                  color: selected
                                      ? colors.primaryFixedDim
                                      : Colors.white,
                                ),
                              ),
                              if (option.subtitle case final subtitle?)
                                Text(
                                  subtitle,
                                  style: design.meta.copyWith(
                                    color: playerMuted,
                                  ),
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
        ),
      ],
    );
  }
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
  Widget build(BuildContext context) => PlayerRemoteShortcuts(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlayerHeader(
          title: tr('选集'),
          subtitle: tr('共 {0} 集', [episodes.length]),
          onClose: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
        ),
        Expanded(
          child: EpisodeGrid(
            episodes: episodes,
            current: current,
            selecting: false,
            selected: const {},
            cineGlass: true,
            touch: isTouchPlatform(context),
            onSelectionChanged: () {},
            onPick: onPick,
          ),
        ),
      ],
    ),
  );
}
