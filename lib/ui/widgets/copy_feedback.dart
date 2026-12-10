import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';

Future<void> copyWithFeedback(
  BuildContext context,
  String text,
  String success,
) async {
  var message = success;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    unawaited(HapticFeedback.mediumImpact().catchError((Object _) {}));
  } catch (_) {
    message = tr('无法复制到剪贴板');
  }
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        content: Text(message),
      ),
    );
}
