import 'package:flutter/widgets.dart';

import '../app_scope.dart';
import '../theme/app_design.dart';

double desktopContentMargin(
  BuildContext context,
  double width, {
  double maxWidth = AppLayoutWidth.wideGrid,
}) {
  if (!width.isFinite || width <= maxWidth ||
      AppScope.formFactorOf(context) != FormFactor.window) {
    return 0;
  }
  return (width - maxWidth) / 2;
}
