import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../../source_organization.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/source_health_badge.dart';

final _moduleMenuStyle = IconButton.styleFrom(
  minimumSize: const Size.square(48),
  visualDensity: VisualDensity.standard,
);

typedef ModuleCardAction = ({String label, IconData icon, VoidCallback run});

class InstalledModuleCard extends StatelessWidget {
  const InstalledModuleCard({
    super.key,
    required this.module,
    required this.update,
    required this.pinned,
    required this.group,
    required this.enabled,
    required this.onToggle,
    required this.onDetails,
    required this.actions,
  });

  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool pinned;
  final String group;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final VoidCallback onDetails;
  final List<ModuleCardAction> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final television = AppScope.of(context).television;
    final error = module.error;
    final summary = error.isEmpty ? module.description : error;
    return GroupCard(
      children: [
        Row(
          children: [
            Expanded(
              child: FocusRing(
                radius: 12,
                child: InkWell(
                  borderRadius: BorderRadius.circular(CineRadius.radiusControl),
                  onTap: onDetails,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            if (pinned)
                              Tooltip(
                                message: tr('常用置顶'),
                                child: Icon(
                                  Icons.push_pin_rounded,
                                  size: CineIconSize.sm,
                                  color: colors.primary,
                                ),
                              ),
                            Flexible(
                              child: Text(
                                module.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            ModuleBadge(
                              label: module.version.isEmpty
                                  ? tr('未标注')
                                  : tr('v{0}', [module.version]),
                            ),
                            if (enabled) SourceHealthBadge(id: module.id),
                            if (group.isNotEmpty) ModuleBadge(label: group),
                            if (module.adult)
                              ModuleBadge(
                                label: tr('限制级'),
                                color: colors.onErrorContainer,
                                background: colors.errorContainer,
                              ),
                            if (update case final version?)
                              ModuleBadge(
                                label: tr('可更新到 {0}', [version.version]),
                                color: colors.onTertiaryContainer,
                                background: colors.tertiaryContainer,
                              ),
                            if (television && !enabled)
                              ModuleBadge(label: tr('已停用')),
                          ],
                        ),
                        if (summary.isNotEmpty)
                          Text(
                            summary,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: error.isEmpty
                                  ? colors.onSurfaceVariant
                                  : colors.error,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (!television) ...[
              FocusRing(
                radius: 20,
                child: Tooltip(
                  message: tr('切换 {0} 的启停状态', [module.name]),
                  child: Switch(
                    value: enabled,
                    onChanged: onToggle,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                  ),
                ),
              ),
              FocusRing(
                radius: 20,
                child: PopupMenuButton<ModuleCardAction>(
                  tooltip: tr('更多操作'),
                  style: _moduleMenuStyle,
                  icon: const Icon(Icons.more_vert_rounded),
                  onSelected: (action) => action.run(),
                  itemBuilder: (_) => [
                    for (final action in actions)
                      PopupMenuItem<ModuleCardAction>(
                        value: action,
                        child: Row(
                          spacing: 12,
                          children: [
                            Icon(action.icon, size: CineIconSize.regular),
                            Flexible(child: Text(action.label)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class ModuleBadge extends StatelessWidget {
  const ModuleBadge({
    super.key,
    required this.label,
    this.color,
    this.background,
  });

  final String label;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background ?? theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(CineRadius.radiusXS),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: color ?? theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class InstalledModuleSectionHeader extends StatelessWidget {
  const InstalledModuleSectionHeader({
    super.key,
    required this.section,
    required this.count,
    required this.collapsed,
    required this.onToggle,
    required this.canEnable,
    required this.canDisable,
    required this.onSetEnabled,
  });

  final SourceSectionKey section;
  final int count;
  final bool collapsed;
  final VoidCallback onToggle;
  final bool canEnable;
  final bool canDisable;
  final ValueChanged<bool> onSetEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = switch (section.kind) {
      SourceSectionKind.pinned => Icons.push_pin_outlined,
      SourceSectionKind.named => Icons.folder_outlined,
      SourceSectionKind.regular => Icons.video_library_outlined,
      SourceSectionKind.restricted => Icons.warning_amber_rounded,
      SourceSectionKind.disabled => Icons.pause_circle_outline_rounded,
    };
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(CineRadius.radiusControl),
      child: Row(
        children: [
          Expanded(
            child: FocusRing(
              radius: 12,
              child: Semantics(
                header: true,
                expanded: !collapsed,
                child: InkWell(
                  borderRadius: BorderRadius.circular(CineRadius.radiusControl),
                  onTap: onToggle,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        spacing: 8,
                        children: [
                          AnimatedRotation(
                            turns: collapsed ? -.25 : 0,
                            duration: Motion.of(
                              context,
                              const Duration(milliseconds: 150),
                            ),
                            child: const Icon(
                              Icons.expand_more_rounded,
                              size: CineIconSize.regular,
                            ),
                          ),
                          Icon(icon, size: CineIconSize.md),
                          Expanded(
                            child: Text(
                              sourceSectionTitle(section),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge,
                            ),
                          ),
                          Text(
                            tr('{0} 个', [count]),
                            style: theme.textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (canEnable || canDisable)
            FocusRing(
              radius: 20,
              child: PopupMenuButton<bool>(
                tooltip: tr('分组操作'),
                style: _moduleMenuStyle,
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: onSetEnabled,
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: true,
                    enabled: canEnable,
                    child: Text(tr('整组启用')),
                  ),
                  PopupMenuItem(
                    value: false,
                    enabled: canDisable,
                    child: Text(tr('整组停用')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class SourceGroupDialog extends StatefulWidget {
  const SourceGroupDialog({
    super.key,
    required this.group,
    required this.groups,
  });

  final String group;
  final List<String> groups;

  @override
  State<SourceGroupDialog> createState() => _SourceGroupDialogState();
}

class _SourceGroupDialogState extends State<SourceGroupDialog> {
  late final _controller = TextEditingController(text: widget.group);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, _controller.text.trim());

  Widget _androidGroupDialog(BuildContext context) => CineDialogPanel(
    title: tr('设置分组'),
    body: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final group in ['', ...widget.groups])
              CineFilterPill(
                label: group.isEmpty ? tr('无分组') : group,
                selected: widget.group == group,
                onPressed: () => Navigator.pop(context, group),
              ),
          ],
        ),
        FormTextField(
          controller: _controller,
          maxLength: sourceGroupNameLimit,
          decoration: cineFieldDecoration(
            context,
            label: tr('新分组名称'),
            icon: Icons.folder_outlined,
          ),
          onSubmitted: (_) => _save(),
        ),
      ],
    ),
    actions: [
      CineFilterPill(label: tr('取消'), onPressed: () => Navigator.pop(context)),
      CineActionPill(label: tr('保存'), onPressed: _save),
    ],
  );

  @override
  Widget build(BuildContext context) => isAndroidUi(context)
      ? _androidGroupDialog(context)
      : AlertDialog(
          title: Text(tr('设置分组')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final group in ['', ...widget.groups])
                      FocusRing(
                        radius: 8,
                        child: ChoiceChip(
                          label: Text(group.isEmpty ? tr('无分组') : group),
                          selected: widget.group == group,
                          onSelected: (_) => Navigator.pop(context, group),
                        ),
                      ),
                  ],
                ),
                FormTextField(
                  controller: _controller,
                  maxLength: sourceGroupNameLimit,
                  decoration: InputDecoration(labelText: tr('新分组名称')),
                  onSubmitted: (_) => _save(),
                ),
              ],
            ),
          ),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('取消')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: FilledButton(onPressed: _save, child: Text(tr('保存'))),
            ),
          ],
        );
}
