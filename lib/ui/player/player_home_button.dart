import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../android/player/android_player_chrome.dart';
import '../app_scope.dart';
import '../theme/android_design.dart';

class PlayerHomeButton extends StatelessWidget {
  const PlayerHomeButton({super.key, this.size = 48, this.glass = true});
  final double size;
  final bool glass;

  static bool available(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.android &&
      AppScope.formFactorOf(context) == FormFactor.phone;

  @override
  Widget build(BuildContext context) {
    void home() => Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
    if (isAndroidUi(context)) {
      return AndroidPlayerAction(
        icon: Icons.home_rounded,
        label: tr('返回主页'),
        glass: glass,
        onPressed: home,
      );
    }
    return IconButton(
      onPressed: home,
      icon: const Icon(Icons.home_rounded),
      color: Colors.white,
      tooltip: tr('返回主页'),
      style: IconButton.styleFrom(
        fixedSize: Size.square(size),
        padding: EdgeInsets.zero,
      ),
    );
  }
}
