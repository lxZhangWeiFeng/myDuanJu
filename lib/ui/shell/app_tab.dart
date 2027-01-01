import 'package:flutter/material.dart';

import '../../app_language.dart';

enum AppTab {
  explore('发现', Icons.explore_outlined, Icons.explore),
  channels('频道', Icons.forum_outlined, Icons.forum_rounded),
  follow('追剧', Icons.bookmark_border_rounded, Icons.bookmark_rounded),
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded);

  const AppTab(this._label, this.icon, this.selectedIcon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;
  final IconData selectedIcon;
}
