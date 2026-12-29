part of '../../users/users_view.dart';

extension _AndroidUsersPresentation on UsersView {
  Future<void> _removeMember(BuildContext context, LocalProfile profile) async {
    if (!store.profile.admin || profile.admin) return;
    final confirmed = await confirmProfileRemoval(context, profile);
    if (confirmed != true || !context.mounted) return;
    await saveSetting(context, () => store.deleteProfile(profile.id));
  }

  Widget _androidUsers(
    BuildContext context,
    List<LocalProfile> profiles, {
    required Widget incognito,
    required Widget startup,
  }) {
    final current = store.profile;
    final admin = current.admin;
    final blocked = profiles.length >= maxProfiles
        ? tr('最多 {0} 个用户', [maxProfiles])
        : !store.adminProtected
        ? tr('请先为管理员设置密码，再添加用户')
        : null;
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        CineGroupedCard(
          padding: EdgeInsets.zero,
          borderRadius: BorderRadius.circular(CineRadius.radiusLG),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: design.glassTier == GlassTier.accessibleSolid
                      ? null
                      : LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            colors.primaryContainer.withValues(alpha: .60),
                            design.surfaceCard,
                          ],
                        ),
                ),
                child: _MemberIdentity(
                  profile: current,
                  current: true,
                  overview: true,
                ),
              ),
              incognito,
              if (current.protected)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: CineFilterPill(
                      label: tr('锁定当前用户'),
                      icon: Icons.lock_outline_rounded,
                      semanticHint: tr('回到登录页，再次使用需要输入密码'),
                      onPressed: store.lock,
                    ),
                  ),
                ),
            ],
          ),
        ),
        SettingsCard(
          children: [
            startup,
            if (admin)
              SettingsTile(
                title: tr('添加用户'),
                icon: Icons.person_add_alt_rounded,
                subtitle: blocked,
                enabled: blocked == null,
                onTap: _edit,
              ),
          ],
        ),
        if (admin && profiles.length > 1 && !store.adminProtected)
          CineNotice(message: tr('管理员当前未设置密码，其他用户可直接切回管理员。'), warning: true),
        CineSectionHeader(title: tr('本机用户'), count: profiles.length),
        Text(
          tr('各用户的追剧和观看记录独立保存，下载文件由本机共享。轻点用户即可切换，有密码的用户需要先验证。'),
          style: design.meta,
        ),
        for (final profile in profiles)
          _MemberCard(
            key: ValueKey('profile-${profile.id}'),
            profile: profile,
            current: current.id == profile.id,
            onSwitch: () => switchToProfile(context, store, profile),
            onEdit: admin ? () => _edit(profile) : null,
            onDelete: admin && !profile.admin
                ? () => _removeMember(context, profile)
                : null,
          ),
      ],
    );
  }
}

class _MemberCard extends StatelessWidget {
  const _MemberCard({
    super.key,
    required this.profile,
    required this.current,
    required this.onSwitch,
    required this.onEdit,
    required this.onDelete,
  });

  final LocalProfile profile;
  final bool current;
  final VoidCallback onSwitch;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final identity = Padding(
      padding: const EdgeInsets.all(12),
      child: _MemberIdentity(profile: profile, current: current),
    );
    return CineGroupedCard(
      padding: EdgeInsets.zero,
      borderColor: current ? colors.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (current)
            identity
          else
            CinePressable(
              expand: true,
              onTap: onSwitch,
              semanticHint: tr('切换用户'),
              child: identity,
            ),
          if (onEdit != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 6,
                runSpacing: 4,
                children: [
                  CineFilterPill(
                    label: tr('编辑'),
                    semanticLabel: tr('编辑 {0}', [profile.name]),
                    icon: Icons.edit_outlined,
                    onPressed: onEdit,
                  ),
                  if (onDelete != null)
                    Semantics(
                      label: profile.name,
                      child: CineActionPill(
                        label: tr('删除用户'),
                        icon: Icons.delete_outline_rounded,
                        danger: true,
                        onPressed: onDelete,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MemberIdentity extends StatelessWidget {
  const _MemberIdentity({
    required this.profile,
    required this.current,
    this.overview = false,
  });
  final LocalProfile profile;
  final bool current;
  final bool overview;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return Row(
      spacing: 12,
      children: [
        ExcludeSemantics(
          child: CircleAvatar(
            radius: overview ? 26 : 21,
            backgroundColor: current ? colors.primary : design.surfaceElevated,
            foregroundColor: current ? colors.onPrimary : design.textPrimary,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                profile.name.characters.firstOrNull?.toUpperCase() ?? '',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              Semantics(
                header: overview,
                child: Text(
                  profile.name,
                  style: overview ? design.pageTitle : design.cardTitle,
                ),
              ),
              Wrap(
                spacing: 5,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  CineBadge(
                    label: profile.admin ? tr('管理员') : tr('普通用户'),
                    tone: profile.admin
                        ? CineBadgeTone.accent
                        : CineBadgeTone.neutral,
                  ),
                  if (current)
                    CineBadge(label: tr('当前'), tone: CineBadgeTone.source),
                  if (profile.protected)
                    Icon(
                      Icons.lock_outline_rounded,
                      size: CineIconSize.sm,
                      color: design.textSecondary,
                      semanticLabel: tr('有密码'),
                    ),
                ],
              ),
              if (!overview) Text(profileSummary(profile), style: design.meta),
            ],
          ),
        ),
        if (!current)
          Icon(
            Icons.chevron_right_rounded,
            size: CineIconSize.regular,
            color: design.textSecondary,
          ),
      ],
    );
  }
}
