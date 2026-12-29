import 'package:flutter/widgets.dart';

abstract final class AppBreakpoints {
  static const compact = 600.0;
  static const wide = 840.0;
  static const expanded = 900.0;

  static double of(BuildContext context) => MediaQuery.sizeOf(context).width;
  static bool isCompact(double width) => width < compact;
  static bool isWide(double width) => width >= wide;
  static bool isExpanded(double width) => width >= expanded;
}
