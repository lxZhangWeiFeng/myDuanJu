import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../android/components/cine_pressable.dart';
import '../android/player/android_player_chrome.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';

class PlayerLockButton extends StatelessWidget {
  const PlayerLockButton({
    super.key,
    required this.locked,
    required this.onPressed,
    this.size = 44,
    this.cineGlass = false,
    this.glass = true,
  });
  final bool locked;
  final VoidCallback onPressed;
  final double size;
  final bool cineGlass;
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final label = locked ? tr('解锁') : tr('锁定');
    if (cineGlass && isAndroidUi(context)) {
      return AndroidPlayerAction(
        icon: locked ? Icons.lock_rounded : Icons.lock_open_rounded,
        label: label,
        glass: glass,
        size: size < 48 ? 48 : size,
        haptic: CineHaptic.none,
        onPressed: onPressed,
      );
    }
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      child: IconButton(
        onPressed: onPressed,
        icon: ToggleIconSwitcher(
          child: Icon(
            locked ? Icons.lock_rounded : Icons.lock_open_rounded,
            key: ValueKey(locked),
            shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
          ),
        ),
        iconSize: 22,
        color: Colors.white,
        tooltip: label,
        style: IconButton.styleFrom(
          fixedSize: Size.square(size),
          padding: EdgeInsets.zero,
          backgroundColor: Colors.black.withValues(alpha: .42),
          shape: CircleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: .16)),
          ),
        ),
      ),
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
    this.cineGlass = false,
  });
  final bool locked;
  final bool cineGlass;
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
    final cine = widget.cineGlass && isAndroidUi(context);
    final unlock = PlayerLockButton(
      locked: true,
      onPressed: widget.onUnlock,
      cineGlass: cine,
    );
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
                      child: cine
                          ? ExcludeFocus(
                              excluding: !_shown,
                              child: ExcludeSemantics(
                                excluding: !_shown,
                                child: unlock,
                              ),
                            )
                          : unlock,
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
