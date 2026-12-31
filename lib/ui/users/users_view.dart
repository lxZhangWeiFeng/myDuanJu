import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../settings/settings_rows.dart';
import '../settings/settings_sections.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import 'password_dialog.dart';
import 'user_editor.dart';

const maxProfiles = 20;

String profileSummary(LocalProfile profile) {
  if (profile.admin) return tr('管理员 · 全部权限');
  final sources = [
    for (final site in SourceSite.values)
      if (profile.sources.contains(site.id)) site.name,
  ];
  return [
    sources.isEmpty ? tr('未开放站源') : sources.join(' / '),
    if (!profile.browse) tr('仅看追剧'),
    profile.download ? tr('可下载') : tr('仅在线观看'),
  ].join(' · ');
}

Future<void> switchToProfile(
  BuildContext context,
  LocalStore store,
  LocalProfile profile,
) async {
  if (!profile.protected) {
    await saveSetting(context, () => store.switchProfile(profile.id));
    return;
  }
  await showPasswordDialog(
    context,
    title: tr('登录 {0}', [profile.name]),
    retryAfter: () => store.passwordRetryAfter,
    onSubmit: (pin) => store.switchProfile(profile.id, pin: pin),
  );
}

class UsersView extends StatefulWidget {
  const UsersView({super.key, required this.store, required this.open});
  final LocalStore store;
  final OpenSubpage open;

  @override
  State<UsersView> createState() => _UsersViewState();
}

class _UsersViewState extends State<UsersView> {
  LocalStore get store => widget.store;
  var _busy = false;

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _switch(LocalProfile profile) =>
      _run(() => switchToProfile(context, store, profile));

  void _edit([LocalProfile? profile]) {
    if (_busy) return;
    var editorBusy = false;
    final store = widget.store;
    widget.open(
      profileEditorTitle(profile),
      (_) => UserEditor(
        store: store,
        profile: profile,
        onBusy: (value) => editorBusy = value,
      ),
      canClose: () => !editorBusy,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.sessionListenable,
    builder: (context, _) {
      final admin = store.profile.admin;
      final profiles = store.profiles;
      final adminProtected = store.adminProtected;
      final blocked = profiles.length >= maxProfiles
          ? tr('最多 {0} 个用户', [maxProfiles])
          : !adminProtected
          ? tr('请先为管理员设置密码，再添加用户')
          : null;
      final incognito = ValueTile<String>(
        title: tr('无痕浏览'),
        subtitle: tr('不保存观看记录、搜索记录与本地缓存，退出或关闭后回到原站源'),
        options: incognitoBrowseModes,
        value: store.incognitoBrowse,
        onChanged: (value) =>
            saveSetting(context, () => store.setIncognitoBrowse(value)),
      );
      final startup = SwitchTile(
        title: tr('启动时需要登录'),
        subtitle: admin ? tr('每次打开应用先选择用户，有密码的用户需验证') : adminOnly,
        value: store.forceLogin,
        onChanged: admin
            ? (value) => saveSetting(context, () => store.setForceLogin(value))
            : null,
      );
      if (useCineUi(context)) {
        return _cineUsers(
          context,
          profiles,
          blocked: blocked,
          incognito: incognito,
          startup: startup,
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          SettingsCard(
            children: [
              for (final profile in profiles)
                ProfileTile(
                  key: ValueKey('profile-${profile.id}'),
                  profile: profile,
                  subtitle: profileSummary(profile),
                  current: profile.id == store.profile.id,
                  onTap: _busy || profile.id == store.profile.id
                      ? null
                      : () => _switch(profile),
                  trailing: admin
                      ? FocusRing(
                          radius: 20,
                          child: IconButton(
                            tooltip: tr('编辑 {0}', [profile.name]),
                            onPressed: _busy ? null : () => _edit(profile),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                        )
                      : null,
                ),
              if (admin)
                SettingsTile(
                  title: tr('添加用户'),
                  subtitle: blocked,
                  icon: Icons.person_add_alt_rounded,
                  enabled: !_busy && blocked == null,
                  onTap: _edit,
                ),
            ],
          ),
          SettingsCard(
            children: [
              incognito,
              startup,
              if (store.profile.protected)
                SettingsTile(
                  title: tr('锁定当前用户'),
                  subtitle: tr('回到登录页，再次使用需要输入密码'),
                  trailing: const Icon(Icons.lock_outline_rounded),
                  enabled: !_busy,
                  onTap: store.lock,
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              [
                tr('各用户的追剧和观看记录独立保存，下载文件由本机共享。轻点用户即可切换，有密码的用户需要先验证。'),
                if (admin && profiles.length > 1 && !adminProtected)
                  tr('管理员当前未设置密码，其他用户可直接切回管理员。'),
              ].join('\n'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
      );
    },
  );

  Future<void> _removeMember(BuildContext context, LocalProfile profile) =>
      _run(() async {
        if (!store.profile.admin || profile.admin || store.locked) return;
        final epoch = store.profileEpoch;
        final confirmed = await confirmProfileRemoval(context, profile);
        if (confirmed != true ||
            !context.mounted ||
            store.profileEpoch != epoch ||
            !store.profile.admin ||
            store.locked) {
          return;
        }
        await saveSetting(context, () => store.deleteProfile(profile.id));
      });

  Widget _cineUsers(
    BuildContext context,
    List<LocalProfile> profiles, {
    required String? blocked,
    required Widget incognito,
    required Widget startup,
  }) {
    final current = store.profile;
    final admin = current.admin;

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
                      onPressed: _busy ? null : store.lock,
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
                enabled: !_busy && blocked == null,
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
            canEdit: admin,
            canDelete: admin && !profile.admin,
            busy: _busy,
            onSwitch: () => _switch(profile),
            onEdit: () => _edit(profile),
            onDelete: () => _removeMember(context, profile),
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
    required this.canEdit,
    required this.canDelete,
    required this.busy,
    required this.onSwitch,
    required this.onEdit,
    required this.onDelete,
  });

  final LocalProfile profile;
  final bool current;
  final bool canEdit;
  final bool canDelete;
  final bool busy;
  final VoidCallback onSwitch;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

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
              onTap: busy ? null : onSwitch,
              semanticHint: tr('切换用户'),
              child: identity,
            ),
          if (canEdit)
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
                    onPressed: busy ? null : onEdit,
                  ),
                  if (canDelete)
                    Semantics(
                      label: profile.name,
                      child: CineActionPill(
                        label: tr('删除用户'),
                        icon: Icons.delete_outline_rounded,
                        danger: true,
                        onPressed: busy ? null : onDelete,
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

class ProfileTile extends StatelessWidget {
  const ProfileTile({
    super.key,
    required this.profile,
    required this.subtitle,
    this.current = false,
    this.onTap,
    this.trailing,
    this.autofocus = false,
  });
  final LocalProfile profile;
  final String subtitle;
  final bool current;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: 68,
        contentPadding: EdgeInsets.fromLTRB(
          20,
          4,
          trailing == null ? 20 : 12,
          4,
        ),
        horizontalTitleGap: 16,
        autofocus: autofocus,
        leading: AnimatedContainer(
          duration: Motion.of(context, Motion.short),
          curve: Motion.standard,
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: current
                ? colors.primaryContainer
                : colors.surfaceContainerHighest,
            shape: BoxShape.circle,
          ),
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(
              end: current
                  ? colors.onPrimaryContainer
                  : colors.onSurfaceVariant,
            ),
            duration: Motion.of(context, Motion.short),
            curve: Motion.standard,
            builder: (context, color, _) =>
                Icon(Icons.person_outline_rounded, size: 22, color: color),
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                profile.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            _Badge(
              visible: current,
              child: Container(
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  tr('当前'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSecondaryContainer,
                  ),
                ),
              ),
            ),
            _Badge(
              visible: profile.protected,
              child: Icon(
                Icons.lock_outline_rounded,
                size: CineIconSize.sm,
                color: colors.onSurfaceVariant,
                semanticLabel: tr('有密码'),
              ),
            ),
          ],
        ),
        subtitle: Text(subtitle),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: !visible,
    child: AnimatedSize(
      duration: Motion.of(context, Motion.short),
      curve: Motion.standard,
      child: ToggleIconSwitcher(
        child: visible
            ? Padding(
                key: const ValueKey(true),
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: child,
              )
            : const SizedBox.shrink(key: ValueKey(false)),
      ),
    ),
  );
}
