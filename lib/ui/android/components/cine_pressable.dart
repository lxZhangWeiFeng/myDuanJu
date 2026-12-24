import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/android_design.dart';
import '../../theme/motion.dart';

enum CineHaptic {
  none,
  selection,
  light,
  medium;

  void _play() {
    if (this == none) return;
    unawaited(switch (this) {
      selection => HapticFeedback.selectionClick(),
      medium => HapticFeedback.mediumImpact(),
      _ => HapticFeedback.lightImpact(),
    });
  }
}

class CinePressable extends StatefulWidget {
  const CinePressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.haptic = CineHaptic.light,
    this.longPressHaptic = CineHaptic.medium,
    this.semanticLabel,
    this.semanticHint,
    this.selected,
    this.checked,
    this.mutuallyExclusive = false,
    this.focusNode,
    this.autofocus = false,
    this.expand = false,
    this.minWidth = kMinInteractiveDimension,
    this.minHeight = kMinInteractiveDimension,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(CineRadius.radiusSM),
    ),
  }) : assert(minWidth >= 0),
       assert(minHeight >= 0);

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final CineHaptic haptic;
  final CineHaptic longPressHaptic;
  final String? semanticLabel;
  final String? semanticHint;
  final bool? selected;
  final bool? checked;
  final bool mutuallyExclusive;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool expand;
  final double minWidth;
  final double minHeight;
  final BorderRadius borderRadius;

  @override
  State<CinePressable> createState() => _CinePressableState();
}

class _CinePressableState extends State<CinePressable> {
  bool _pressed = false;
  bool _focused = false;

  void _tap() {
    widget.haptic._play();
    widget.onTap?.call();
  }

  void _longPress() {
    widget.longPressHaptic._play();
    widget.onLongPress?.call();
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap == null ? null : _tap;
    final onLongPress = widget.onLongPress == null ? null : _longPress;
    final enabled = onTap != null || onLongPress != null;
    final pressed = enabled && _pressed;
    final reduced = Motion.reduced(context);
    final colors = Theme.of(context).colorScheme;
    final content = ExcludeSemantics(
      excluding: widget.semanticLabel != null,
      child: widget.child,
    );
    return Semantics(
      container: true,
      button: widget.checked == null,
      enabled: enabled,
      selected: widget.selected,
      checked: widget.checked,
      inMutuallyExclusiveGroup: widget.mutuallyExclusive,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      child: CallbackShortcuts(
        bindings: {
          if (onLongPress != null) ...{
            const SingleActivator(LogicalKeyboardKey.contextMenu): onLongPress,
            const SingleActivator(LogicalKeyboardKey.f10, shift: true):
                onLongPress,
            if (onTap == null) ...{
              const SingleActivator(LogicalKeyboardKey.enter): onLongPress,
              const SingleActivator(LogicalKeyboardKey.space): onLongPress,
            },
          },
        },
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            onSecondaryTap: onLongPress,
            borderRadius: widget.borderRadius,
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            enableFeedback: false,
            splashFactory: NoSplash.splashFactory,
            onHighlightChanged: (value) => setState(() => _pressed = value),
            onFocusChange: (value) => setState(() => _focused = value),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: widget.minWidth,
                minHeight: widget.minHeight,
              ),
              child: AnimatedScale(
                scale: pressed && !reduced ? 0.97 : 1,
                duration: reduced
                    ? Duration.zero
                    : Duration(milliseconds: pressed ? 80 : 200),
                curve: pressed ? Curves.easeOutCubic : Curves.easeOutBack,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: widget.borderRadius,
                    color: pressed && reduced
                        ? colors.onSurface.withValues(alpha: 0.08)
                        : null,
                    border: enabled && _focused
                        ? Border.all(color: colors.onSurface, width: 2)
                        : null,
                  ),
                  child: widget.expand
                      ? content
                      : Align(widthFactor: 1, heightFactor: 1, child: content),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
