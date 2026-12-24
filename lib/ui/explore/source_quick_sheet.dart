import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../android/components/cine_browse.dart';
import '../android/components/glass_surface.dart';
import '../android/pages/android_quick_sheets.dart';
import '../app_scope.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';

enum SourceQuickAction { pin, uninstall }

Future<SourceQuickAction?> showSourceQuickActions(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  required FormFactor form,
}) {
  final epoch = store.profileEpoch;
  bool allowed() =>
      store.profileEpoch == epoch &&
      store.profile.admin &&
      !store.locked &&
      store.allowsSource(source.id);
  if (!allowed()) return Future.value();

  final animation = Motion.reduced(context) ? AnimationStyle.noAnimation : null;
  Widget content(BuildContext panel) => ListenableBuilder(
    listenable: Listenable.merge([
      store.sessionListenable,
      store.sourceListenable,
    ]),
    builder: (context, _) {
      final customGroup = store.sourceGroupOf(source.id).trim();
      return _SourceQuickMenu(
        source: source,
        current: store.source == source.id,
        pinned: store.isSourcePinned(source.id),
        group: customGroup.isNotEmpty ? customGroup : source.groupLabel,
        television: form == FormFactor.television,
        onSelect: allowed() ? (action) => Navigator.pop(panel, action) : null,
      );
    },
  );

  if (isAndroidUi(context)) {
    return showGlassBottomSheet<SourceQuickAction>(
      context: context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (panel) => ListenableBuilder(
        listenable: Listenable.merge([
          store.sessionListenable,
          store.sourceListenable,
        ]),
        builder: (context, _) {
          final pinned = store.isSourcePinned(source.id);
          final customGroup = store.sourceGroupOf(source.id).trim();
          return AndroidSourceSheet(
            source: source,
            current: store.source == source.id,
            pinned: pinned,
            group: customGroup.isNotEmpty ? customGroup : source.groupLabel,
            items: [
              CineMenuItem(
                icon: pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                label: pinned ? tr('取消置顶') : tr('置顶站源'),
                onPressed: allowed()
                    ? () => Navigator.pop(panel, SourceQuickAction.pin)
                    : null,
              ),
              CineMenuItem(
                icon: Icons.delete_outline_rounded,
                label: tr('卸载站源'),
                destructive: true,
                onPressed: allowed()
                    ? () => Navigator.pop(panel, SourceQuickAction.uninstall)
                    : null,
              ),
            ],
          );
        },
      ),
    );
  }
  if (form == FormFactor.phone && !desktopPlatform) {
    return showModalBottomSheet<SourceQuickAction>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      sheetAnimationStyle: animation,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (panel) => Semantics(
        label: tr('站源快捷操作'),
        container: true,
        explicitChildNodes: true,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: content(panel),
          ),
        ),
      ),
    );
  }
  return showDialog<SourceQuickAction>(
    context: context,
    useRootNavigator: form == FormFactor.television,
    animationStyle: animation,
    builder: (panel) => AlertDialog(
      semanticLabel: tr('站源快捷操作'),
      scrollable: true,
      contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      content: SizedBox(width: 360, child: content(panel)),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.pop(panel),
            child: Text(tr('取消')),
          ),
        ),
      ],
    ),
  );
}

class _SourceQuickMenu extends StatelessWidget {
  const _SourceQuickMenu({
    required this.source,
    required this.current,
    required this.pinned,
    required this.group,
    required this.television,
    required this.onSelect,
  });

  final SourceSite source;
  final bool current;
  final bool pinned;
  final String group;
  final bool television;
  final ValueChanged<SourceQuickAction>? onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metadata = [
      if (current) tr('当前站源'),
      if (pinned) tr('已置顶'),
      if (group.isNotEmpty) group,
      if (source.adult) tr('限制级'),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Semantics(
                header: true,
                child: Text(
                  source.name,
                  style: theme.textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                metadata.isEmpty ? source.id : metadata.join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        for (final action in SourceQuickAction.values)
          FocusRing(
            radius: 12,
            child: ListTile(
              minTileHeight: 48,
              autofocus: television && action == SourceQuickAction.pin,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              enabled: onSelect != null,
              iconColor: action == SourceQuickAction.uninstall
                  ? theme.colorScheme.error
                  : null,
              textColor: action == SourceQuickAction.uninstall
                  ? theme.colorScheme.error
                  : null,
              leading: Icon(switch (action) {
                SourceQuickAction.pin =>
                  pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                SourceQuickAction.uninstall => Icons.delete_outline_rounded,
              }),
              title: Text(switch (action) {
                SourceQuickAction.pin => pinned ? tr('取消置顶') : tr('置顶站源'),
                SourceQuickAction.uninstall => tr('卸载站源'),
              }),
              onTap: onSelect == null ? null : () => onSelect!(action),
            ),
          ),
      ],
    );
  }
}
