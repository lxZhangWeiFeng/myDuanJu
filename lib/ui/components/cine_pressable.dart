import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart' show focusVisible;

enum CineHaptic {
  none,
  selection,
  light,
  medium;

  void play(BuildContext context) {
    if (this == none || !isTouchPlatform(context)) return;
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
    this.focusColor,
    this.hoverColor,
    this.autofocus = false,
    this.expand = false,
    this.minWidth = kMinInteractiveDimension,
    this.minHeight = kMinInteractiveDimension,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(CineRadius.radiusControl),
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
  final Color? focusColor;
  final Color? hoverColor;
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
  bool _hovered = false;
  FocusNode? _focusNode;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_focusNode ??= FocusNode());

  @override
  void didUpdateWidget(CinePressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      _syncFocus(_effectiveFocusNode.hasFocus);
    }
    if (widget.hoverColor != null) _hovered = false;
    if (widget.onTap == null && widget.onLongPress == null) {
      _pressed = false;
      _hovered = false;
    }
  }

  void _syncFocus(bool value) {
    if (_focused == value) return;
    _focused = value;
    if (value) {
      FocusManager.instance.addHighlightModeListener(_highlightChanged);
    } else {
      FocusManager.instance.removeHighlightModeListener(_highlightChanged);
    }
  }

  void _highlightChanged(FocusHighlightMode mode) {
    if (mounted && _focused) setState(() {});
  }

  @override
  void dispose() {
    _syncFocus(false);
    _focusNode?.dispose();
    super.dispose();
  }

  void _tap() {
    widget.haptic.play(context);
    widget.onTap?.call();
  }

  void _longPress() {
    widget.longPressHaptic.play(context);
    widget.onLongPress?.call();
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap == null ? null : _tap;
    final onLongPress = widget.onLongPress == null ? null : _longPress;
    final enabled = onTap != null || onLongPress != null;
    final activate = onTap ?? onLongPress;
    final focusNode = _effectiveFocusNode;
    final pressed = enabled && _pressed;
    final contrast = MediaQuery.highContrastOf(context);
    final showFocus =
        enabled && _focused && (contrast || focusVisible(_focused));
    final reduced = Motion.reduced(context);
    final colors = Theme.of(context).colorScheme;
    final hovered = enabled && _hovered;
    final desktop = isDesktopUi(context);
    final content = ExcludeSemantics(
      excluding: widget.semanticLabel != null,
      child: widget.child,
    );
    Widget align(Widget child) => widget.expand
        ? child
        : Align(widthFactor: 1, heightFactor: 1, child: child);
    return Semantics(
      container: true,
      button: widget.checked == null,
      enabled: enabled,
      selected: widget.selected,
      checked: widget.checked,
      inMutuallyExclusiveGroup: widget.mutuallyExclusive,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (!focusNode.hasPrimaryFocus || event is! KeyDownEvent) {
            return KeyEventResult.ignored;
          }
          final keyboard = HardwareKeyboard.instance;
          if (activate != null &&
              (const SingleActivator(
                    LogicalKeyboardKey.enter,
                  ).accepts(event, keyboard) ||
                  const SingleActivator(
                    LogicalKeyboardKey.space,
                  ).accepts(event, keyboard))) {
            activate();
          } else if (onLongPress != null &&
              (const SingleActivator(
                    LogicalKeyboardKey.contextMenu,
                  ).accepts(event, keyboard) ||
                  const SingleActivator(
                    LogicalKeyboardKey.f10,
                    shift: true,
                  ).accepts(event, keyboard))) {
            onLongPress();
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            onSecondaryTap: onLongPress,
            borderRadius: widget.borderRadius,
            focusNode: focusNode,
            autofocus: widget.autofocus,
            enableFeedback: false,
            splashFactory: NoSplash.splashFactory,
            onHighlightChanged: (value) => setState(() => _pressed = value),
            canRequestFocus: enabled,
            onFocusChange: (value) => setState(() => _syncFocus(value)),
            onHover: widget.hoverColor == null
                ? (value) => setState(() => _hovered = value)
                : null,
            hoverColor: widget.hoverColor ?? Colors.transparent,
            focusColor: Colors.transparent,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: widget.minWidth,
                minHeight: widget.minHeight,
              ),
              child: align(
                AnimatedScale(
                  scale: pressed && !reduced ? 0.97 : 1,
                  duration: reduced
                      ? Duration.zero
                      : Duration(milliseconds: pressed ? 80 : 200),
                  curve: pressed ? Curves.easeOutCubic : Motion.standard,
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.short),
                    curve: Motion.standard,
                    foregroundDecoration: BoxDecoration(
                      borderRadius: widget.borderRadius,
                      color: pressed && reduced
                          ? colors.onSurface.withValues(alpha: 0.08)
                          : hovered && widget.hoverColor == null
                          ? colors.onSurface.withValues(
                              alpha: desktop ? .09 : .05,
                            )
                          : null,
                      border: showFocus
                          ? Border.all(
                              color:
                                  widget.focusColor ??
                                  (contrast
                                      ? colors.onSurface
                                      : colors.primary),
                              width: contrast ? 3 : 2,
                            )
                          : null,
                    ),
                    child: content,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
