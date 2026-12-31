import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_settings.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/motion/motion_widgets.dart';

Future<bool> showPasswordDialog(
  BuildContext context, {
  required String title,
  String? helper,
  DateTime Function()? retryAfter,
  required Future<void> Function(String pin) onSubmit,
}) async =>
    await showDialog<bool>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => _PasswordDialog(
        title: title,
        helper: helper,
        retryAfter: retryAfter,
        onSubmit: onSubmit,
      ),
    ) ??
    false;

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.title,
    required this.helper,
    required this.retryAfter,
    required this.onSubmit,
  });
  final String title;
  final String? helper;
  final DateTime Function()? retryAfter;
  final Future<void> Function(String pin) onSubmit;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog>
    with SingleTickerProviderStateMixin {
  late final _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 350),
  );
  final _pin = TextEditingController();
  var _busy = false;
  String? _error;
  Timer? _timer;
  int _remaining = 0;

  @override
  void initState() {
    super.initState();
    _syncCooldown();
  }

  void _syncCooldown() {
    _timer?.cancel();
    final left = widget.retryAfter?.call().difference(DateTime.now());
    if (left == null || left <= Duration.zero) {
      _remaining = 0;
      return;
    }
    _remaining = (left.inMicroseconds / Duration.microsecondsPerSecond).ceil();
    _timer = Timer(left - Duration(seconds: _remaining - 1), () {
      if (mounted) setState(_syncCooldown);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _shake.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _remaining > 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_pin.text);
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = failure is StateError ? failure.message : '$failure';
          _syncCooldown();
        });
        if (!Motion.reduced(context)) _shake.forward(from: 0);
      }
    }
  }

  Widget _animatedField(Widget field) => AnimatedBuilder(
    animation: _shake,
    builder: (context, child) => Transform.translate(
      offset: Offset(
        math.sin(_shake.value * math.pi * 4) * 8 * (1 - _shake.value),
        0,
      ),
      child: child,
    ),
    child: field,
  );

  Widget _cineDialog(BuildContext context) {
    final design = AppDesign.of(context);
    final enabled = !_busy && _remaining == 0;
    final error = Theme.of(context).colorScheme.error;
    return CineDialogPanel(
      title: widget.title,
      scrollActions: true,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (widget.helper case final helper?)
            Text(helper, style: design.meta),
          _animatedField(
            CinePasswordField(
              controller: _pin,
              label: tr('密码'),
              autofocus: enabled,
              enabled: enabled,
              onSubmitted: (_) => _submit(),
            ),
          ),
          if (_error case final message?)
            Semantics(
              liveRegion: true,
              child: Text(message, style: design.body.copyWith(color: error)),
            ),
          if (_remaining > 0)
            Text(
              tr('{0} 秒后可重试', [_remaining]),
              style: tabular(
                design.cardTitle.copyWith(
                  color: error,
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ),
      actions: [
        CineFilterPill(
          label: tr('取消'),
          onPressed: _busy ? null : () => Navigator.pop(context, false),
        ),
        CineActionPill(
          label: _busy ? tr('正在验证…') : tr('登录'),
          onPressed: enabled ? _submit : null,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: useCineUi(context)
        ? _cineDialog(context)
        : AlertDialog(
            title: Text(widget.title),
            content: SizedBox(
              width: 352,
              child: _animatedField(
                FormTextField(
                  controller: _pin,
                  autofocus: true,
                  obscure: true,
                  enabled: !_busy && _remaining == 0,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: tr('密码'),
                    helperText: widget.helper,
                    errorText: _remaining > 0
                        ? tr('{0} 秒后可重试', [_remaining])
                        : _error,
                  ),
                ),
              ),
            ),
            actions: [
              FocusRing(
                radius: 20,
                child: TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context, false),
                  child: Text(tr('取消')),
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton(
                  onPressed: _busy || _remaining > 0 ? null : _submit,
                  child: FadeSwitcher(
                    duration: Motion.short,
                    child: Text(
                      _busy ? tr('正在验证…') : tr('登录'),
                      key: ValueKey(_busy),
                    ),
                  ),
                ),
              ),
            ],
          ),
  );
}
