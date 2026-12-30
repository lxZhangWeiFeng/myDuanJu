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
import '../android/player/android_player_chrome.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import 'episode_grid.dart';
import 'playback_sheets.dart';
import 'player_surface.dart' show formatClock;

bool get castSupported => true;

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
  if (!controller.active || controller.leaving) return null;
  controller.setMinimized(false);
  try {
    return await Navigator.of(context, rootNavigator: true).push<(int, double)>(
      MaterialPageRoute(builder: (_) => CastPage(controller: controller)),
    );
  } finally {
    if (controller.active && !controller.leaving) controller.setMinimized(true);
  }
}

Future<void> startCast(BuildContext context, PlaybackSession session) async {
  final scope = AppScope.of(context);
  final controller = scope.castSession;
  if (controller == null) return;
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
        !session.usable ||
        session.exiting) {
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
              session.detail.drama.id != dramaId) {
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
        picked = device;
        Navigator.pop(context);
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

  Future<void> _select(_DeviceRow row) async {
    if (_locked) return;
    setState(() {
      _connecting = row.device.id;
      _error = null;
    });
    try {
      final registered = _live
          .where((device) => _sameDevice(device, row.device))
          .firstOrNull;
      final device = registered ?? await _probe(row.device, _searchVersion);
      if (!mounted) return;
      await widget.store.rememberCastDevice(
        device,
        manual: row.saved?.manual ?? false,
      );
      if (mounted) widget.onPick(device);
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
    if (_locked || _manualDialogOpen) return;
    _manualDialogOpen = true;
    final input = TextEditingController();
    var submitted = false;
    try {
      final address = await showDialog<String>(
        context: context,
        builder: (context) {
          void submit() {
            if (submitted || input.text.trim().isEmpty) return;
            submitted = true;
            Navigator.pop(context, input.text.trim());
          }

          return AlertDialog(
            title: Text(tr('手动输入设备')),
            content: TextField(
              controller: input,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(hintText: tr('输入电视 IP 或设备描述地址')),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('取消')),
              ),
              FilledButton(onPressed: submit, child: Text(tr('连接'))),
            ],
          );
        },
      );
      if (!mounted || address == null) return;
      setState(() {
        _adding = true;
        _error = null;
      });
      await _discoveryReady;
      final device = await widget.repository.castAddDevice(address);
      await widget.store.rememberCastDevice(device, manual: true);
      if (mounted) widget.onPick(device);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      input.dispose();
      _manualDialogOpen = false;
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  void dispose() {
    _searchVersion++;
    _finishSearch();
    unawaited(widget.repository.castDiscoverStop().catchError((Object _) {}));
    super.dispose();
  }

  Widget _deviceTile(BuildContext context, _DeviceRow row) {
    final device = row.device;
    final registered = _live.any((entry) => _sameDevice(entry, device));
    final probing = _probes.containsKey(device.id);
    final host = Uri.tryParse(device.id)?.host;
    final subtitle = [
      if (row.saved case final saved?) saved.manual ? tr('手动添加') : tr('最近使用'),
      if (host != null && host.isNotEmpty) host,
      if (!registered && _probeErrors.contains(device.id)) tr('暂时离线，点击重试'),
      if (probing) tr('正在检测…'),
    ].join(' · ');
    final tile = ListTile(
      leading: _connecting == device.id
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(registered ? Icons.cast_connected_rounded : Icons.tv_rounded),
      title: Text(device.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      onTap: _locked ? null : () => unawaited(_select(row)),
      trailing: row.saved == null
          ? const Icon(Icons.chevron_right_rounded)
          : IconButton(
              tooltip: tr('移除已保存设备'),
              onPressed: _locked ? null : () => unawaited(_remove(row.saved!)),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
    );
    return isAndroidUi(context)
        ? Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AndroidPlayerGlass(child: tile),
          )
        : tile;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CastSheetHeader(
          title: tr('选择投屏设备'),
          actions: [
            IconButton(
              onPressed: _searching || _locked ? null : _search,
              tooltip: tr('重新搜索'),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        Center(
          child: TextButton.icon(
            onPressed: _locked ? null : _manual,
            icon: _adding
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.dns_outlined),
            label: Text(tr('手动输入设备')),
          ),
        ),
        if (Platform.isIOS)
          ListTile(
            leading: const Icon(Icons.airplay_rounded),
            title: Text(tr('AirPlay 隔空播放')),
            subtitle: Text(tr('打开系统投屏设备选择器')),
            onTap: () => unawaited(AppDevice.showAirPlayPicker()),
          ),
        if (_searching) const LinearProgressIndicator(minHeight: 2),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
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
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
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
  double? _drag;
  bool _choosing = false;
  bool _ending = false;
  bool _requestingBattery = false;
  bool _savingKeepAlive = false;
  bool _closing = false;
  String? _uiError;

  bool get _enabled =>
      _cast.active && !_cast.busy && !_cast.leaving && !_ending;

  @override
  void initState() {
    super.initState();
    _cast.addListener(_changed);
  }

  @override
  void didUpdateWidget(CastPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      _cast.addListener(_changed);
    }
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (!_cast.active && !_ending && !_closing) {
      _closing = true;
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || route == null) return;
        final navigator = Navigator.of(context);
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
    if (_ending || _cast.leaving) return;
    _cast.setMinimized(true);
    Navigator.pop(context);
  }

  Future<void> _end() async {
    if (_ending || _cast.leaving) return;
    setState(() => _ending = true);
    final progress = await _cast.stop();
    if (mounted) Navigator.pop(context, (progress.index, progress.position));
  }

  Future<void> _chooseEpisode() async {
    if (!_enabled || _choosing) return;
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
            picked = index;
            Navigator.pop(context);
          },
        ),
      );
      if (mounted && _cast.active && !_cast.leaving && picked != null) {
        await _cast.playEpisode(picked!, force: true);
      }
    } finally {
      _choosing = false;
    }
  }

  Future<void> _switchDevice() async {
    if (!_enabled || _choosing) return;
    _choosing = true;
    try {
      final device = await _pickCastDevice(
        context,
        _cast.repository,
        _cast.store,
      );
      if (mounted && _cast.active && !_cast.leaving && device != null) {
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
    if (!_enabled || _choosing) return;
    _choosing = true;
    T? picked;
    try {
      await showPlayerSheet(
        context,
        (context) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CastSheetHeader(title: title),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final option in options)
                    ListTile(
                      selected: current == option.value,
                      leading: Icon(
                        current == option.value
                            ? Icons.check_circle_rounded
                            : Icons.circle_outlined,
                      ),
                      title: Text(option.label),
                      subtitle: option.subtitle == null
                          ? null
                          : Text(option.subtitle!),
                      onTap: () {
                        picked = option.value;
                        Navigator.pop(context);
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
        fitContent: true,
      );
      if (mounted && _cast.active && !_cast.leaving && picked != null) {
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
    setState(() => _requestingBattery = true);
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
    setState(() => _savingKeepAlive = true);
    try {
      await _cast.store.setCastKeepAliveAudio(enabled);
    } catch (error) {
      if (mounted) setState(() => _uiError = '$error');
    } finally {
      if (mounted) setState(() => _savingKeepAlive = false);
    }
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

  Widget _action(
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
        label: label,
        text: text ? label : null,
        caption: caption,
        emphasized: emphasized,
        size: emphasized ? 64 : AndroidPlayerAction.defaultHitSize,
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
    return IconButton(
      onPressed: onPressed,
      tooltip: label,
      iconSize: emphasized ? 32 : 24,
      constraints: BoxConstraints(
        minHeight: emphasized ? 64 : 48,
        minWidth: emphasized ? 64 : 48,
      ),
      icon: caption == null
          ? Icon(icon)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon),
                Text(caption, style: AppDesign.of(context).meta),
              ],
            ),
    );
  }

  Widget _information(BuildContext context) {
    final design = AppDesign.of(context);
    return _panel(
      context,
      child: Column(
        spacing: 16,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              SizedBox(
                width: 72,
                height: 104,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: CoverImage(
                    drama: _cast.detail.drama,
                    repository: _cast.repository,
                    placeholder: const Center(
                      child: Icon(Icons.movie_outlined),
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
                        const Icon(Icons.cast_connected_rounded, size: 18),
                        Expanded(
                          child: Text(_cast.device.name, style: design.meta),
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
                    Text(_cast.currentEpisode.label, style: design.body),
                    Text(castPlaybackLabel(_cast), style: design.meta),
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
              Chip(
                avatar: Icon(
                  _cast.activeMode == 'direct'
                      ? Icons.wifi_rounded
                      : Icons.phone_android_rounded,
                  size: 18,
                ),
                label: Text(
                  _cast.activeMode == 'direct' ? tr('电视直连') : tr('本机中转'),
                ),
              ),
              if (_skips)
                Chip(
                  avatar: const Icon(Icons.skip_next_rounded, size: 18),
                  label: Text(tr('已启用跳过片头/片尾')),
                ),
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _action(
                context,
                icon: Icons.list_rounded,
                label: tr('选集'),
                text: true,
                onPressed: _enabled ? _chooseEpisode : null,
              ),
              _action(
                context,
                icon: Icons.cast_rounded,
                label: tr('切换设备'),
                text: true,
                onPressed: _enabled ? _switchDevice : null,
              ),
              _action(
                context,
                icon: Icons.swap_calls_rounded,
                label: _modeLabel(_cast.relayMode),
                text: true,
                onPressed: _enabled ? _chooseMode : null,
              ),
              if (_cast.qualities.length > 1)
                _action(
                  context,
                  icon: Icons.high_quality_outlined,
                  label: tr('清晰度'),
                  text: true,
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
                _action(
                  context,
                  icon: Icons.alt_route_rounded,
                  label: tr('线路'),
                  text: true,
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
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }

  Widget _volumeControls(BuildContext context) {
    final enabled = _enabled && _cast.started && _cast.canVolume;
    final known = enabled && _cast.volumeKnown;
    return _panel(
      context,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          _action(
            context,
            icon: _cast.muted
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
            label: _cast.muted ? tr('取消静音') : tr('静音'),
            onPressed: enabled
                ? () => unawaited(_cast.setMute(!_cast.muted))
                : null,
          ),
          if (known)
            _action(
              context,
              icon: Icons.remove_rounded,
              label: tr('降低音量'),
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
                      style: AppDesign.of(context).meta,
                    ),
                  ),
          ),
          if (known)
            _action(
              context,
              icon: Icons.add_rounded,
              label: tr('提高音量'),
              onPressed: () => _cast.queueVolume(_cast.volume + 5, flush: true),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              _cast.volumeKnown ? '${_cast.volume}%' : '—',
              style: AppDesign.of(context).meta,
            ),
          ),
        ],
      ),
    );
  }

  Widget _protection(BuildContext context) => _panel(
    context,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            _cast.batteryOptimizationIgnored
                ? Icons.battery_charging_full_rounded
                : Icons.battery_alert_rounded,
          ),
          title: Text(
            _cast.batteryOptimizationIgnored
                ? tr('后台保活已就绪')
                : tr('建议允许后台无限制运行'),
          ),
          subtitle: Text(
            _cast.batteryOptimizationIgnored
                ? tr('已忽略电池优化，投屏时仍请保持应用运行')
                : tr('为减少熄屏断流，请将本应用的电池用量设为“无限制”'),
          ),
        ),
        if (!_cast.batteryOptimizationIgnored)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: _requestingBattery || _cast.leaving
                  ? null
                  : _requestBattery,
              child: Text(tr('前往电池设置')),
            ),
          ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('熄屏静音保活')),
          subtitle: Text(tr('仅本机中转时生效，使用静音音轨减少系统熄屏冻结网络，不会播放声音')),
          value: _cast.store.castKeepAliveAudio,
          onChanged: _savingKeepAlive || _cast.leaving ? null : _setKeepAlive,
        ),
      ],
    ),
  );

  Widget _transportControls(BuildContext context) {
    final seekable = _enabled && _cast.started && _cast.duration > 0;
    final max = _cast.duration > 0 ? _cast.duration : 1.0;
    final shown = (_drag ?? _cast.position).clamp(0.0, max);
    final playing = _cast.state == 'playing';
    return _panel(
      context,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
      child: Column(
        spacing: 8,
        children: [
          Slider(
            value: shown,
            max: max,
            semanticFormatterCallback: (value) =>
                formatClock(Duration(milliseconds: (value * 1000).round())),
            onChanged: seekable
                ? (value) => setState(() => _drag = value)
                : null,
            onChangeEnd: seekable
                ? (value) {
                    setState(() => _drag = null);
                    unawaited(_cast.seekTo(value));
                  }
                : null,
          ),
          Text(
            '${formatClock(Duration(milliseconds: (shown * 1000).round()))} / ${formatClock(Duration(milliseconds: (_cast.duration * 1000).round()))}',
            style: AppDesign.of(
              context,
            ).meta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                _action(
                  context,
                  icon: Icons.skip_previous_rounded,
                  label: tr('上一集'),
                  onPressed: _enabled && _cast.hasPrevious
                      ? () => unawaited(_cast.playEpisode(_cast.index - 1))
                      : null,
                ),
                _action(
                  context,
                  icon: Icons.replay_rounded,
                  label: tr('快退 15 秒'),
                  caption: '15s',
                  onPressed: seekable
                      ? () => unawaited(_cast.seekTo(_cast.position - 15))
                      : null,
                ),
                _action(
                  context,
                  icon: _cast.error != null || !_cast.started
                      ? Icons.refresh_rounded
                      : playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  label: _cast.error != null || !_cast.started
                      ? tr('重试')
                      : playing
                      ? tr('暂停')
                      : tr('播放'),
                  emphasized: true,
                  onPressed: _enabled
                      ? () {
                          if (_cast.error != null || !_cast.started) {
                            unawaited(_cast.retry());
                          } else {
                            unawaited(_cast.togglePlaying());
                          }
                        }
                      : null,
                ),
                _action(
                  context,
                  icon: Icons.forward_rounded,
                  label: tr('快进 15 秒'),
                  caption: '15s',
                  onPressed: seekable
                      ? () => unawaited(_cast.seekTo(_cast.position + 15))
                      : null,
                ),
                _action(
                  context,
                  icon: Icons.skip_next_rounded,
                  label: tr('下一集'),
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
              leading: IconButton(
                tooltip: tr('收起投屏'),
                onPressed: _ending || _cast.leaving ? null : _minimize,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
            body: !active
                ? const SizedBox.shrink()
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: design.canvas,
                      gradient: isAndroidUi(context)
                          ? LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                colors.primaryContainer.withValues(alpha: .44),
                                design.canvas,
                                Colors.black,
                              ],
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
                                if (_cast.vpnWarning)
                                  _panel(
                                    context,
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
                                            style: TextStyle(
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

class _CastSheetHeader extends StatelessWidget {
  const _CastSheetHeader({required this.title, this.actions = const []});
  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => isAndroidUi(context)
      ? AndroidPlayerHeader(
          title: title,
          actions: actions,
          onClose: () => Navigator.pop(context),
        )
      : SheetHeader(
          children: [
            Expanded(
              child: Text(title, style: AppDesign.of(context).sectionTitle),
            ),
            ...actions,
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: tr('关闭'),
            ),
          ],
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _CastSheetHeader(title: tr('选集')),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text(
          tr('共 {0} 集', [episodes.length]),
          style: AppDesign.of(context).meta,
        ),
      ),
      Expanded(
        child: EpisodeGrid(
          episodes: episodes,
          current: current,
          selecting: false,
          selected: const {},
          cineGlass: isAndroidUi(context),
          touch: true,
          onSelectionChanged: () {},
          onPick: onPick,
        ),
      ),
    ],
  );
}
