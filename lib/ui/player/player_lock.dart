import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../components/cine_pressable.dart';
import '../theme/motion.dart';
import 'player_chrome.dart';

class PlayerLockButton extends StatelessWidget {
  const PlayerLockButton({
    super.key,
    required this.locked,
    required this.onPressed,
    this.glass = true,
  });
  final bool locked;
  final VoidCallback onPressed;
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final label = locked ? tr('解锁') : tr('锁定');
    return PlayerAction(
      icon: locked ? Icons.lock_rounded : Icons.lock_open_rounded,
      label: label,
      glass: glass,
      haptic: CineHaptic.none,
      onPressed: onPressed,
    );
  }
}

class PlayerLockOverlay extends StatefulWidget {
  const PlayerLockOverlay({
    super.key,
    required this.locked,
    required this.onUnlock,
    required this.onBlocked,
    required this.alignments,
    this.padding = EdgeInsets.zero,
  });
  final bool locked;
  final VoidCallback onUnlock;
  final VoidCallback onBlocked;
  final List<AlignmentGeometry> alignments;
  final EdgeInsetsGeometry padding;

  @override
  State<PlayerLockOverlay> createState() => PlayerLockOverlayState();
}

class PlayerLockOverlayState extends State<PlayerLockOverlay> {
  static const _visibleFor = Duration(seconds: 3);
  Timer? _hideTimer;
  bool _shown = true;

  void reveal() {
    if (!mounted || !widget.locked) return;
    if (!_shown) setState(() => _shown = true);
    _scheduleHide();
  }

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void didUpdateWidget(PlayerLockOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked == oldWidget.locked) return;
    if (!widget.locked) {
      _hideTimer?.cancel();
      _hideTimer = null;
      return;
    }
    _shown = true;
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_visibleFor, () {
      if (!mounted || !widget.locked) return;
      setState(() => _shown = false);
    });
  }

  void _tap() {
    if (!_shown) {
      setState(() => _shown = true);
    } else {
      widget.onBlocked();
    }
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.locked) return const SizedBox.shrink();
    final unlock = PlayerLockButton(locked: true, onPressed: widget.onUnlock);
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(behavior: HitTestBehavior.opaque, onTap: _tap),
        Padding(
          padding: widget.padding,
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final alignment in widget.alignments)
                Align(
                  alignment: alignment,
                  child: IgnorePointer(
                    ignoring: !_shown,
                    child: AnimatedOpacity(
                      opacity: _shown ? 1 : 0,
                      duration: Motion.of(context, Motion.medium),
                      curve: Motion.standard,
                      child: ExcludeFocus(
                        excluding: !_shown,
                        child: ExcludeSemantics(
                          excluding: !_shown,
                          child: unlock,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
