import 'dart:io';

import 'package:flutter/material.dart';

import '../app_language.dart';
import '../boss_key.dart';
import '../desktop_player_bindings.dart';
import '../local_store.dart';
import 'theme/app_design.dart';

Future<void> showDesktopShortcutGuide(BuildContext context, LocalStore store) =>
    showDialog<void>(
      context: context,
      builder: (context) {
        final design = AppDesign.of(context);
        final bindings = store.playbackPreferences.desktopBindings;
        return AlertDialog(
          constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
          scrollable: true,
          title: Text(tr('快捷键速查')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: CineSpace.spaceXS,
            children: [
              Text(tr('播放器快捷键'), style: design.sectionTitle),
              for (final action in PlayerInputAction.values)
                _ShortcutRow(
                  label: action.label,
                  keys: bindings.labels(action).join(' / '),
                ),
              _ShortcutRow(label: tr('宽屏'), keys: tr('点击播放器的宽屏按钮')),
              const Divider(),
              Text(tr('应用快捷键'), style: design.sectionTitle),
              if (Platform.isMacOS || Platform.isWindows)
                _ShortcutRow(
                  label: tr('老板键'),
                  keys: bossKeyEnabled.value
                      ? bossKey.value?.label ?? ''
                      : tr('关闭'),
                ),
              _ShortcutRow(label: tr('翻页'), keys: 'Page Up / Page Down'),
              _ShortcutRow(label: tr('返回'), keys: 'Esc'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        );
      },
    );

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow({required this.label, required this.keys});

  final String label;
  final String keys;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CineSpace.spaceSM,
      children: [
        Expanded(child: Text(label, style: design.body)),
        Expanded(
          child: Text(
            keys.isEmpty ? tr('未绑定') : keys,
            textAlign: TextAlign.end,
            style: design.meta,
          ),
        ),
      ],
    );
  }
}
