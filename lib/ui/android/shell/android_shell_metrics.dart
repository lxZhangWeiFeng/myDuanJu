import 'package:flutter/widgets.dart';

import '../../theme/android_design.dart';

class AndroidShellMetrics extends InheritedWidget {
  const AndroidShellMetrics({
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

  static AndroidShellMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AndroidShellMetrics>();

  static double bottomClearanceOf(BuildContext context) =>
      maybeOf(context)?.bottomClearance ??
      bottomDockClearance(context, hasNavDock: false, hasDockedBar: false);

  @override
  bool updateShouldNotify(AndroidShellMetrics oldWidget) =>
      bottomClearance != oldWidget.bottomClearance ||
      hasNavDock != oldWidget.hasNavDock ||
      hasDockedBar != oldWidget.hasDockedBar ||
      hasRail != oldWidget.hasRail;
}
