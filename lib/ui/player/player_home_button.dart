import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import 'player_chrome.dart';

class PlayerHomeButton extends StatelessWidget {
  const PlayerHomeButton({super.key, this.glass = true});
  final bool glass;

  static bool available(BuildContext context) =>
      AppScope.isMobilePhone(context);

  @override
  Widget build(BuildContext context) {
    void home() => Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
    return PlayerAction(
      icon: Icons.home_rounded,
      label: tr('返回主页'),
      glass: glass,
      onPressed: home,
    );
  }
}
