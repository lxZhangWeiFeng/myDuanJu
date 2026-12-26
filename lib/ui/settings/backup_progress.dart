import 'dart:async';

import 'package:flutter/material.dart';

import '../android/components/cine_collection.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';

Future<T> runBackupTask<T>(
  BuildContext context,
  String message,
  Future<T> Function() task,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    animationStyle: AnimationStyle.noAnimation,
    builder: (dialog) {
      final progress = Motion.reduced(dialog)
          ? const Icon(Icons.hourglass_top_rounded)
          : const LinearProgressIndicator();
      return PopScope(
        canPop: false,
        child: Semantics(
          liveRegion: true,
          child: isAndroidUi(dialog)
              ? CineDialogPanel(title: message, body: progress)
              : AlertDialog(title: Text(message), content: progress),
        ),
      );
    },
  );
  unawaited(navigator.push(route));
  try {
    return await task();
  } finally {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }
}
