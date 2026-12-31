import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_settings.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

String profileEditorTitle(LocalProfile? profile) => profile == null
    ? tr('添加用户')
    : profile.admin
    ? tr('编辑管理员')
    : tr('编辑用户');

Future<bool?> confirmProfileRemoval(
  BuildContext context,
  LocalProfile profile,
) {
  final title = tr('删除 {0}？', [profile.name]);
  final message = tr('会同时删除该用户的追剧和观看记录，下载文件保留。');
  if (useCineUi(context)) {
    return showCineConfirm(
      context,
      title: title,
      message: message,
      action: tr('删除'),
      danger: true,
    );
  }
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ),
      ],
    ),
  );
}

class UserEditor extends StatefulWidget {
  const UserEditor({
    super.key,
    required this.store,
    required this.onBusy,
    this.profile,
  });
  final ValueChanged<bool> onBusy;
  final LocalStore store;
  final LocalProfile? profile;

  @override
  State<UserEditor> createState() => _UserEditorState();
}

class _UserEditorState extends State<UserEditor> {
  late final _name = TextEditingController(text: widget.profile?.name ?? '');
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  late final _sources = {
    ...?widget.profile?.sources,
    if (widget.profile == null)
      for (final site in SourceSite.values) site.id,
  };
  late var _download = widget.profile?.download ?? true;
  late var _browse = widget.profile?.browse ?? true;
  var _clearPin = false;
  var _busy = false;
  var _closing = false;
  String? _error;
  final _errorAnchor = GlobalKey();

  bool get _blocked => _busy || _closing;
  LocalProfile? get _profile => widget.profile;
  bool get _admin => _profile?.admin ?? false;

  @override
  void dispose() {
    if (_busy) widget.onBusy(false);
    _name.dispose();
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _run(Future<bool> Function() task) async {
    if (_blocked) return;
    final onBusy = widget.onBusy;
    var close = false;
    onBusy(true);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      close = await task();
    } catch (failure) {
      if (mounted) {
        setState(
          () => _error = failure is StateError ? failure.message : '$failure',
        );
        if (useCineUi(context)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_errorAnchor.currentContext case final anchor?) {
              Scrollable.ensureVisible(anchor, alignment: .45);
            }
          });
        }
      }
    } finally {
      onBusy(false);
      if (mounted) {
        setState(() {
          _busy = false;
          _closing = close;
        });
      }
    }
    if (!mounted || !_closing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(Navigator.maybePop(context));
    });
  }

  void _save() => _run(() async {
    if (_profile == null && !widget.store.adminProtected) {
      throw StateError(tr('请先为管理员设置密码，再添加用户'));
    }
    if (!_clearPin && _pin.text != _confirm.text) {
      throw StateError(tr('两次输入的密码不一致'));
    }
    await widget.store.saveProfile(
      id: _profile?.id,
      name: _name.text,
      sources: _sources.toList(),
      download: _download,
      browse: _browse,
      pin: _clearPin
          ? ''
          : _pin.text.isEmpty
          ? null
          : _pin.text,
    );
    return true;
  });

  Future<void> _delete() => _run(() async {
    final profile = _profile!;
    final epoch = widget.store.profileEpoch;
    final confirmed = await confirmProfileRemoval(context, profile);
    if (confirmed != true ||
        !mounted ||
        widget.store.profileEpoch != epoch ||
        widget.store.locked ||
        !widget.store.profile.admin) {
      return false;
    }
    await widget.store.deleteProfile(profile.id);
    return true;
  });

  (String, String) get _pinText {
    final profile = _profile;
    if (profile == null) return (tr('设置密码（可选）'), tr('不设密码时切换到该用户无需验证'));
    if (profile.protected) return (tr('新密码'), tr('留空保留原密码'));
    return (tr('设置密码（可选）'), tr('不设密码时切换到该用户无需验证'));
  }

  Widget _clearPassword({required bool enabled}) => GroupCard(
    children: [
      SwitchTile(
        title: tr('取消此用户密码'),
        subtitle: tr('保存后切换到该用户不再需要验证'),
        value: _clearPin,
        onChanged: !enabled
            ? null
            : (value) => setState(() => _clearPin = value),
      ),
    ],
  );

  Widget _permissions({required bool enabled}) => GroupCard(
    children: [
      SwitchTile(
        title: tr('允许浏览发现与搜索'),
        subtitle: tr('关闭后隐藏发现页与搜索，仅可观看追剧和观看记录中的剧集'),
        value: _browse,
        onChanged: !enabled ? null : (value) => setState(() => _browse = value),
      ),
      SwitchTile(
        title: tr('允许下载'),
        subtitle: tr('可下载和管理本机视频；关闭后仅在线观看，下载入口置灰'),
        value: _download,
        onChanged: !enabled
            ? null
            : (value) => setState(() => _download = value),
      ),
    ],
  );

  Widget _cineFields(BuildContext context, int selected) {
    final design = AppDesign.of(context);
    final (pinLabel, pinHint) = _pinText;
    final editablePin = !_blocked && !_clearPin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (_error case final error?)
          Semantics(
            key: _errorAnchor,
            liveRegion: true,
            child: CineNotice(message: error, warning: true),
          ),
        CineGroupedCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 14,
            children: [
              FormTextField(
                controller: _name,
                enabled: !_blocked,
                maxLength: 40,
                decoration: cineFieldDecoration(
                  context,
                  label: tr('用户名'),
                  hint: tr('1 至 40 个字符'),
                  icon: Icons.person_outline_rounded,
                ),
              ),
              CinePasswordField(
                controller: _pin,
                label: pinLabel,
                enabled: editablePin,
                textInputAction: TextInputAction.next,
              ),
              CinePasswordField(
                controller: _confirm,
                label: tr('再次输入密码'),
                enabled: editablePin,
              ),
              if (!_clearPin)
                Text(
                  [tr('6 至 128 个字符'), pinHint].join(' · '),
                  style: design.meta,
                ),
            ],
          ),
        ),
        if (_profile?.protected == true) _clearPassword(enabled: !_blocked),
        if (_admin)
          CineNotice(message: tr('管理员可以访问全部站源和功能；如需限制其他用户切回管理员，可为管理员设置密码。'))
        else ...[
          _permissions(enabled: !_blocked),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                header: true,
                child: Text(tr('允许访问的站源'), style: design.sectionTitle),
              ),
              CineBadge(
                label: tr('已选 {0} 个', [selected]),
                tone: CineBadgeTone.accent,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _sourcePill(SourceSite site) {
    final allowed = _sources.contains(site.id);
    return CineFilterPill(
      key: ValueKey(site.id),
      label: site.name,
      selected: allowed,
      icon: allowed ? Icons.check_rounded : null,
      onPressed: _blocked
          ? null
          : () => setState(() {
              if (allowed) {
                _sources.remove(site.id);
              } else {
                _sources.add(site.id);
              }
            }),
    );
  }

  Widget _cineEditor(BuildContext context) {
    final sites = SourceSite.values;
    final selected = sites.where((site) => _sources.contains(site.id)).length;
    final cellHeight = math.max(
      48.0,
      MediaQuery.textScalerOf(context).scale(12) * 2.6 + 20,
    );
    return CinePageFrame(
      title: profileEditorTitle(_profile),
      maxContentWidth: AppLayoutWidth.settings,
      back: true,
      busy: _busy,
      actions: [
        CineActionPill(label: tr('保存'), onPressed: _blocked ? null : _save),
      ],
      body: (context, top, bottom, inset) => LayoutBuilder(
        builder: (context, constraints) {
          final columns = ((constraints.maxWidth - 2 * inset + 8) / 140)
              .floor()
              .clamp(1, 4);
          return CineCollectionScroll(
            top: top,
            bottom: bottom,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: inset),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(child: _cineFields(context, selected)),
                    if (!_admin) ...[
                      const SliverToBoxAdapter(child: SizedBox(height: 8)),
                      SliverGrid.builder(
                        itemCount: sites.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 6,
                          mainAxisExtent: cellHeight,
                        ),
                        itemBuilder: (context, index) =>
                            _sourcePill(sites[index]),
                      ),
                      if (_profile != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 18),
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: CineActionPill(
                                label: tr('删除用户'),
                                icon: Icons.delete_outline_rounded,
                                danger: true,
                                onPressed: _blocked ? null : _delete,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: useCineUi(context) ? _cineEditor(context) : _television(context),
  );
  Widget _television(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (pinLabel, pinHint) = _pinText;
    final canClear = _profile?.protected == true;
    final pinFields = [
      _Field(
        label: pinLabel,
        controller: _pin,
        hint: tr('至少 6 位'),
        obscure: true,
        enabled: !_blocked && !_clearPin,
      ),
      _Field(
        label: tr('再次输入密码'),
        controller: _confirm,
        obscure: true,
        enabled: !_blocked && !_clearPin,
      ),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 20,
                children: [
                  _Field(
                    label: tr('用户名'),
                    controller: _name,
                    enabled: !_blocked,
                    hint: tr('1 至 40 个字符'),
                    maxLength: 40,
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      LayoutBuilder(
                        builder: (context, constraints) =>
                            constraints.maxWidth >= 456
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 16,
                                children: [
                                  for (final field in pinFields)
                                    Expanded(child: field),
                                ],
                              )
                            : Column(spacing: 20, children: pinFields),
                      ),
                      Text(
                        pinHint,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        if (canClear) ...[
          const SizedBox(height: 12),
          _clearPassword(enabled: !_blocked),
        ],
        if (!_admin) ...[
          const SizedBox(height: 12),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('允许访问的站源'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      tr('已选 {0} 个', [
                        SourceSite.values
                            .where((site) => _sources.contains(site.id))
                            .length,
                      ]),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = (constraints.maxWidth / 200).floor().clamp(
                      1,
                      4,
                    );
                    final sites = SourceSite.values;
                    return Column(
                      children: [
                        for (var row = 0; row < sites.length; row += columns)
                          Row(
                            children: [
                              for (var i = row; i < row + columns; i++)
                                Expanded(
                                  child: i < sites.length
                                      ? _SourceCheck(
                                          name: sites[i].name,
                                          value: _sources.contains(sites[i].id),
                                          onChanged: _blocked
                                              ? null
                                              : (value) => setState(
                                                  () => value
                                                      ? _sources.add(
                                                          sites[i].id,
                                                        )
                                                      : _sources.remove(
                                                          sites[i].id,
                                                        ),
                                                ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _permissions(enabled: !_blocked),
        ],
        if (_admin) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              tr('管理员可以访问全部站源和功能；如需限制其他用户切回管理员，可为管理员设置密码。'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
        if (_error case final error?) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              error,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.error),
            ),
          ),
        ],
        const SizedBox(height: 24),
        Row(
          spacing: 12,
          children: [
            if (_profile != null && !_admin)
              FocusRing(
                radius: 20,
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: colors.error),
                  onPressed: _blocked ? null : _delete,
                  child: Text(tr('删除用户')),
                ),
              ),
            const Spacer(),
            FocusRing(
              radius: 20,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                ),
                onPressed: _blocked ? null : _save,
                child: Text(_busy ? tr('正在保存…') : tr('保存')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    this.hint,
    this.obscure = false,
    this.enabled = true,
    this.maxLength,
  });
  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscure;
  final bool enabled;
  final int? maxLength;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            fontSize: 13,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        FormTextField(
          controller: controller,
          enabled: enabled,
          obscure: obscure,
          maxLength: maxLength,
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(CineRadius.radiusControl),
            ),
          ),
        ),
      ],
    );
  }
}

class _SourceCheck extends StatelessWidget {
  const _SourceCheck({
    required this.name,
    required this.value,
    required this.onChanged,
  });
  final String name;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: FocusRing(
      radius: 24,
      scale: 1,
      child: Material(
        type: MaterialType.transparency,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusColor: AppScope.of(context).television
              ? Colors.transparent
              : null,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          child: SizedBox(
            height: 48,
            child: Row(
              spacing: 4,
              children: [
                ExcludeFocus(
                  child: Checkbox(
                    value: value,
                    onChanged: onChanged == null
                        ? null
                        : (value) => onChanged!(value!),
                  ),
                ),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyLarge?.copyWith(fontSize: 15),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
