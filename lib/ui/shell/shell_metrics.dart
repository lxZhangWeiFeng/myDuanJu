import 'package:flutter/widgets.dart';

import '../theme/app_design.dart';

class ShellMetrics extends InheritedWidget {
  const ShellMetrics({
    super.key,
    required this.bottomClearance,
    required this.hasNavDock,
    required this.hasDockedBar,
    required this.hasRail,
    required super.child,
  });

  final double bottomClearance;
  final bool hasNavDock;
  final bool hasDockedBar;
  final bool hasRail;

  static ShellMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellMetrics>();

  static double bottomClearanceOf(BuildContext context) =>
      maybeOf(context)?.bottomClearance ??
      bottomDockClearance(context, hasNavDock: false, hasDockedBar: false);

  @override
  bool updateShouldNotify(ShellMetrics oldWidget) =>
      bottomClearance != oldWidget.bottomClearance ||
      hasNavDock != oldWidget.hasNavDock ||
      hasDockedBar != oldWidget.hasDockedBar ||
      hasRail != oldWidget.hasRail;
}

typedef AndroidShellMetrics = ShellMetrics;
