import 'package:flutter/material.dart';

import '../app_language.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import '../models.dart';
import 'android/pages/android_entry.dart';
import 'app_scope.dart';
import 'settings/settings_page.dart';
import 'theme/android_design.dart';
import 'theme/motion.dart';
import 'widgets/focus_ring.dart';

var _devicesReady = false;

class DeviceRegistrationGate extends StatefulWidget {
  const DeviceRegistrationGate({
    super.key,
    required this.store,
    required this.child,
  });
  final LocalStore store;
  final Widget child;

  @override
  State<DeviceRegistrationGate> createState() => _DeviceRegistrationGateState();
}

class _DeviceRegistrationGateState extends State<DeviceRegistrationGate> {
  @override
  void initState() {
    super.initState();
    if (!_devicesReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open());
    }
  }

  Future<void> _open() async {
    if (!mounted) return;
    final repository = AppScope.of(context).repository;
    final sources = SourceSite.values
        .where((site) => site.devices && widget.store.sourceEnabled(site.id))
        .toList();
    final pending = await Future.wait([
      for (final site in sources)
        repository.sourceDevices(site.id).catchError((_) => false),
    ]);
    final unready = [
      for (var index = 0; index < sources.length; index++)
        if (!pending[index]) sources[index],
    ];
    var ready = unready.isEmpty;
    if (!ready && mounted) {
      ready =
          await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            animationStyle: isAndroidUi(context) && Motion.reduced(context)
                ? AnimationStyle.noAnimation
                : null,
            builder: (_) => _RegistrationDialog(
              repository: repository,
              store: widget.store,
              sources: unready,
            ),
          ) ??
          false;
    }
    if (ready && mounted) setState(() => _devicesReady = true);
  }

  @override
  Widget build(BuildContext context) => _devicesReady
      ? widget.child
      : const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class _RegistrationDialog extends StatefulWidget {
  const _RegistrationDialog({
    required this.repository,
    required this.store,
    required this.sources,
  });
  final AppRepository repository;
  final LocalStore store;
  final List<SourceSite> sources;

  @override
  State<_RegistrationDialog> createState() => _RegistrationDialogState();
}

class _RegistrationDialogState extends State<_RegistrationDialog> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _register();
  }

  Future<void> _register() async {
    if (_error != null) setState(() => _error = null);
    String error;
    try {
      var ready = true;
      for (final site in widget.sources) {
        ready =
            await widget.repository.sourceDevices(site.id, register: true) &&
            ready;
      }
      if (ready) {
        if (mounted) Navigator.pop(context, true);
        return;
      }
      error = tr('设备注册未完成，请重试');
    } catch (failure) {
      error = '$failure';
    }
    if (mounted) setState(() => _error = error);
  }

  Future<void> _openProxy() async {
    await openProxySettings(context, widget.store);
    if (mounted) await _register();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final title = error == null ? tr('正在注册设备...') : tr('设备注册失败');
    final content = error == null
        ? Row(
            spacing: 16,
            children: [
              const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              Flexible(
                child: Text(
                  tr('正在注册{0}的设备，完成后自动进入', [
                    widget.sources.map((site) => site.name).join(tr('、')),
                  ]),
                ),
              ),
            ],
          )
        : Text(tr('{0}\n\n可以直接重试，或在网络设置中修改代理后重试。', [error]));
    if (isAndroidUi(context)) {
      return PopScope(
        canPop: false,
        child: AndroidEntryDialog(
          icon: error == null
              ? Icons.devices_rounded
              : Icons.warning_amber_rounded,
          title: title,
          body: content,
          warning: error != null,
          actions: [
            if (error != null)
              OutlinedButton(
                style: androidEntryButtonStyle,
                onPressed: _openProxy,
                child: Text(tr('网络设置')),
              ),
          ],
          primaryAction: error == null
              ? null
              : FilledButton(
                  autofocus: true,
                  style: androidEntryButtonStyle,
                  onPressed: _register,
                  child: Text(tr('重试')),
                ),
        ),
      );
    }
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(title),
        content: content,
        actions: error == null
            ? null
            : [
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _openProxy,
                    child: Text(tr('网络设置')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: FilledButton(
                    autofocus: true,
                    onPressed: _register,
                    child: Text(tr('重试')),
                  ),
                ),
              ],
      ),
    );
  }
}
