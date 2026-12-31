import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../components/cine_cards.dart';
import '../components/cine_entry.dart';
import '../components/cine_pressable.dart';
import '../settings/backup_actions.dart';
import '../settings/settings_rows.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'users_view.dart';

class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final _entered = <Object>{};
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = failure is StateError ? failure.message : '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _switch(LocalProfile profile) => _run(() async {
    await switchToProfile(context, widget.store, profile);
    return null;
  });

  Future<void> _recover() =>
      _run(() => recoverBackupFile(context, widget.store));

  Future<void> _export() => _run(() => exportRecoveryFile(widget.store));

  Future<void> _reload() => _run(() async {
    await widget.store.reload();
    return null;
  });

  Widget _cineUnlock(BuildContext context, String? failure) {
    final store = widget.store;
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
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
                    const Center(child: CineEntryMark(size: 76, round: true)),
                    CineEntryHeading(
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
                          for (final (index, profile) in store.profiles.indexed)
                            _ProfileCard(
                              key: ValueKey('profile-${profile.id}'),
                              profile: profile,
                              autofocus: index == 0,
                              onTap: _busy ? null : () => _switch(profile),
                            ),
                        ],
                      )
                    else
                      _RecoveryCard(
                        error: failure,
                        onRecover: _busy ? null : _recover,
                        onExport: _busy ? null : _export,
                        onReload: _busy ? null : _reload,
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

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final error = store.configurationError;
    if (useCineUi(context)) return _cineUnlock(context, error);
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: televisionInset,
              vertical: 27,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppLayoutWidth.compactDialog,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 24,
                children: [
                  EnterOnce(
                    id: 'logo',
                    played: _entered,
                    child: Icon(
                      Icons.play_circle_fill_rounded,
                      color: theme.colorScheme.primary,
                      size: 72,
                    ),
                  ),
                  EnterOnce(
                    id: 'heading',
                    played: _entered,
                    index: 1,
                    child: _Heading(
                      title: error == null ? tr('选择用户') : tr('本地记录已锁定'),
                      message: error,
                    ),
                  ),
                  if (error == null)
                    EnterOnce(
                      id: 'profiles',
                      played: _entered,
                      index: 2,
                      child: SettingsCard(
                        children: [
                          for (final (index, profile) in store.profiles.indexed)
                            ProfileTile(
                              key: ValueKey('profile-${profile.id}'),
                              profile: profile,
                              subtitle: profile.admin ? tr('管理员') : tr('普通用户'),
                              autofocus: index == 0,
                              onTap: _busy ? null : () => _switch(profile),
                            ),
                        ],
                      ),
                    )
                  else ...[
                    FocusRing(
                      radius: 24,
                      child: FilledButton(
                        autofocus: true,
                        style: _buttonStyle,
                        onPressed: _busy ? null : _recover,
                        child: Text(tr('从备份恢复')),
                      ),
                    ),
                    FocusRing(
                      radius: 24,
                      child: OutlinedButton(
                        style: _buttonStyle,
                        onPressed: _busy ? null : _export,
                        child: Text(tr('导出原始配置')),
                      ),
                    ),
                    FocusRing(
                      radius: 24,
                      child: TextButton(
                        style: _buttonStyle,
                        onPressed: _busy ? null : _reload,
                        child: Text(tr('重新读取')),
                      ),
                    ),
                  ],
                ],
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
            style: cineEntryButtonStyle,
            onPressed: onRecover,
            icon: const Icon(
              Icons.settings_backup_restore_rounded,
              size: CineIconSize.regular,
            ),
            label: Text(tr('从备份恢复'), textAlign: TextAlign.center),
          ),
          OutlinedButton(
            style: cineEntryButtonStyle,
            onPressed: onExport,
            child: Text(tr('导出原始配置'), textAlign: TextAlign.center),
          ),
          TextButton(
            style: cineEntryButtonStyle,
            onPressed: onReload,
            child: Text(tr('重新读取'), textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

final _buttonStyle = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
  textStyle: const WidgetStatePropertyAll(
    TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
  ),
);

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.message});
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      spacing: 6,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (message case final message?)
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.6,
            ),
          ),
      ],
    );
  }
}
