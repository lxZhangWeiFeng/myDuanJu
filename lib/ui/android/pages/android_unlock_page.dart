import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../local_profiles.dart';
import '../../theme/app_design.dart';
import '../../components/cine_cards.dart';
import '../../components/cine_pressable.dart';
import 'android_entry.dart';

class AndroidUnlockPage extends StatelessWidget {
  const AndroidUnlockPage({
    super.key,
    required this.profiles,
    required this.error,
    required this.onSelect,
    required this.onRecover,
    required this.onExport,
    required this.onReload,
  });

  final List<LocalProfile> profiles;
  final String? error;
  final ValueChanged<LocalProfile>? onSelect;
  final VoidCallback? onRecover;
  final VoidCallback? onExport;
  final VoidCallback? onReload;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final failure = error;
    return Scaffold(
      backgroundColor: design.canvas,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: design.glassTier == GlassTier.accessibleSolid
              ? null
              : RadialGradient(
                  center: const Alignment(0, -0.65),
                  radius: 0.9,
                  colors: [
                    Color.lerp(design.canvas, colors.primaryContainer, 0.72)!,
                    design.canvas,
                  ],
                ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: CineSpace.spaceMD,
                vertical: CineSpace.spaceXXL,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppLayoutWidth.compactDialog,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CineSpace.spaceXL,
                  children: [
                    const Center(
                      child: AndroidEntryMark(size: 76, round: true),
                    ),
                    AndroidEntryHeading(
                      title: failure == null ? tr('选择用户') : tr('本地记录已锁定'),
                      subtitle: failure == null
                          ? tr('请选择用户继续，有密码的用户需要先验证。')
                          : null,
                    ),
                    if (failure == null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: CineSpace.spaceXS,
                        children: [
                          for (final (index, profile) in profiles.indexed)
                            _ProfileCard(
                              key: ValueKey('profile-${profile.id}'),
                              profile: profile,
                              autofocus: index == 0,
                              onTap: onSelect == null
                                  ? null
                                  : () => onSelect!(profile),
                            ),
                        ],
                      )
                    else
                      _RecoveryCard(
                        error: failure,
                        onRecover: onRecover,
                        onExport: onExport,
                        onReload: onReload,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    super.key,
    required this.profile,
    required this.autofocus,
    required this.onTap,
  });

  final LocalProfile profile;
  final bool autofocus;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final role = profile.admin ? tr('管理员') : tr('普通用户');
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));
    return CinePressable(
      autofocus: autofocus,
      expand: true,
      borderRadius: radius,
      onTap: onTap,
      semanticLabel: [
        profile.name,
        role,
        if (profile.protected) tr('有密码'),
      ].join(tr('，')),
      child: CineGroupedCard(
        borderRadius: radius,
        child: Row(
          spacing: CineSpace.spaceSM,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: profile.admin
                  ? colors.primaryContainer
                  : design.surfaceElevated,
              foregroundColor: profile.admin
                  ? colors.onPrimaryContainer
                  : design.textPrimary,
              child: Text(
                profile.name.characters.firstOrNull?.toUpperCase() ?? '',
                maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CineSpace.spaceXXS,
                children: [
                  Text(
                    profile.name,
                    style: design.cardTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  CineBadge(
                    label: role,
                    tone: profile.admin
                        ? CineBadgeTone.accent
                        : CineBadgeTone.neutral,
                  ),
                ],
              ),
            ),
            Icon(
              profile.protected
                  ? Icons.lock_outline_rounded
                  : Icons.chevron_right_rounded,
              color: design.textSecondary,
              size: CineIconSize.regular,
            ),
          ],
        ),
      ),
    );
  }
}

class _RecoveryCard extends StatelessWidget {
  const _RecoveryCard({
    required this.error,
    required this.onRecover,
    required this.onExport,
    required this.onReload,
  });

  final String error;
  final VoidCallback? onRecover;
  final VoidCallback? onExport;
  final VoidCallback? onReload;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return CineGroupedCard(
      borderColor: Color.lerp(design.surfaceCard, design.danger, 0.48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CineSpace.spaceSM,
        children: [
          Row(
            spacing: CineSpace.spaceXS,
            children: [
              ExcludeSemantics(
                child: Icon(Icons.warning_amber_rounded, color: design.danger),
              ),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(tr('本地配置不可用'), style: design.sectionTitle),
                ),
              ),
            ],
          ),
          Text(error, style: design.body.copyWith(color: design.textSecondary)),
          FilledButton.icon(
            autofocus: true,
            style: androidEntryButtonStyle,
            onPressed: onRecover,
            icon: const Icon(
              Icons.settings_backup_restore_rounded,
              size: CineIconSize.regular,
            ),
            label: Text(tr('从备份恢复'), textAlign: TextAlign.center),
          ),
          OutlinedButton(
            style: androidEntryButtonStyle,
            onPressed: onExport,
            child: Text(tr('导出原始配置'), textAlign: TextAlign.center),
          ),
          TextButton(
            style: androidEntryButtonStyle,
            onPressed: onReload,
            child: Text(tr('重新读取'), textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}
