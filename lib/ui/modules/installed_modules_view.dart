import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../widgets/focus_ring.dart';
import '../widgets/source_filters.dart';

enum _ModuleFilter {
  all,
  enabled,
  disabled,
  updates,
  unavailable;

  String get label => switch (this) {
    all => tr('全部状态'),
    enabled => tr('已启用'),
    disabled => tr('已禁用'),
    updates => tr('可更新'),
    unavailable => tr('不可用'),
  };

  bool matches({
    required bool available,
    required bool enabled,
    required bool hasUpdate,
  }) => switch (this) {
    all => true,
    _ModuleFilter.enabled => available && enabled,
    disabled => available && !enabled,
    updates => hasUpdate,
    unavailable => !available,
  };
}

class InstalledModulesView extends StatefulWidget {
  const InstalledModulesView({
    super.key,
    required this.modules,
    required this.updates,
    required this.store,
    required this.busy,
    required this.onOpen,
    required this.onSetEnabled,
    this.error,
  });

  final List<SourceModule> modules;
  final Map<String, ModuleIndexEntry> updates;
  final LocalStore store;
  final bool busy;
  final String? error;
  final void Function(SourceModule module, ModuleIndexEntry? update) onOpen;
  final Future<void> Function(List<SourceModule> modules, bool enabled)
  onSetEnabled;

  @override
  State<InstalledModulesView> createState() => _InstalledModulesViewState();
}

class _InstalledModulesViewState extends State<InstalledModulesView> {
  final _query = TextEditingController();
  var _rating = SourceRatingFilter.all;
  var _filter = _ModuleFilter.all;
  Set<String>? _selected;
  bool _moving = false;

  LocalStore get _store => widget.store;
  bool get _admin => !_store.locked && _store.profile.admin;
  bool get _canManage => _admin && !widget.busy && !_moving;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  bool _available(SourceModule module) =>
      module.error.isEmpty && SourceSite.isAvailable(module.id);

  List<SourceModule> _visible() {
    final modules = {for (final module in widget.modules) module.id: module};
    final order = {
      ..._store.sourceOrder,
      for (final site in SourceSite.allValues) site.id,
      ...modules.keys,
    };
    return [
      for (final id in order)
        if (modules[id] case final module?
            when _rating.matches(module.adult) &&
                matchesSource(module.name, id, _query.text) &&
                _filter.matches(
                  available: _available(module),
                  enabled: _store.sourceEnabled(id),
                  hasUpdate: widget.updates.containsKey(id),
                ))
          module,
    ];
  }

  void _filterBy(VoidCallback update) => setState(() {
    update();
    if (_selected case final selection?) {
      selection.retainAll(_visible().map((module) => module.id));
    }
  });

  Future<void> _reorder(List<SourceModule> shown, int from, int to) async {
    if (!_canManage || from == to) return;
    setState(() => _moving = true);
    try {
      await saveSetting(
        context,
        () => _store.moveSource(
          [for (final module in shown) module.id],
          from,
          to,
          otherInstalled: widget.modules.map((module) => module.id),
        ),
      );
    } finally {
      if (mounted) setState(() => _moving = false);
    }
  }

  Future<void> _applyBatch(List<SourceModule> targets, bool enabled) async {
    if (!_canManage || targets.isEmpty) return;
    final epoch = _store.profileEpoch;
    if (!enabled) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(tr('禁用 {0} 个站源？', [targets.length])),
          content: Text(tr('这些站源中正在下载的剧集会暂停。')),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog),
                child: Text(tr('取消')),
              ),
            ),
            FocusRing(
              radius: 20,
              child: FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(tr('禁用')),
              ),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted || _store.profileEpoch != epoch) return;
    }
    if (!_canManage) return;
    await widget.onSetEnabled(targets, enabled);
    if (!mounted || !_admin || _store.profileEpoch != epoch) return;
    setState(() {
      _selected?.removeAll(
        targets
            .where((m) => _store.sourceEnabled(m.id) == enabled)
            .map((m) => m.id),
      );
    });
  }

  Widget _button(String label, VoidCallback? onPressed, {IconData? icon}) =>
      FocusRing(
        radius: 20,
        child: icon == null
            ? TextButton(onPressed: onPressed, child: Text(label))
            : TextButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(label),
              ),
      );

  Widget _header(int shown, bool canSelect, {required bool selecting}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          if (widget.error case final error?)
            Text(error, style: TextStyle(color: theme.colorScheme.error)),
          SourceSearchField(
            controller: _query,
            onChanged: () => _filterBy(() {}),
            letterKeyboard: _store.televisionKeyboard,
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              SourceFilterMenu(
                value: _rating,
                options: SourceRatingFilter.values,
                label: (value) => value.label,
                onChanged: (value) => _filterBy(() => _rating = value),
              ),
              SourceFilterMenu(
                value: _filter,
                options: _ModuleFilter.values,
                label: (value) => value.label,
                onChanged: (value) => _filterBy(() => _filter = value),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('显示 {0}/{1} 个站源', [shown, widget.modules.length]),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (_admin && !selecting)
                _button(
                  tr('批量管理'),
                  _canManage && canSelect
                      ? () => setState(() => _selected = {})
                      : null,
                  icon: Icons.checklist_rounded,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _batchBar(List<SourceModule> available, Set<String> selection) {
    final selected = [
      for (final module in available)
        if (selection.contains(module.id)) module,
    ];
    final enable = selected.where((m) => !_store.sourceEnabled(m.id)).toList();
    final disable = selected.where((m) => _store.sourceEnabled(m.id)).toList();
    final allSelected =
        available.isNotEmpty && selected.length == available.length;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(tr('已选 {0} 个', [selected.length])),
                  _button(
                    allSelected ? tr('取消全选') : tr('全选结果'),
                    !_canManage || available.isEmpty
                        ? null
                        : () => setState(() {
                            selection.clear();
                            if (!allSelected) {
                              selection.addAll(available.map((m) => m.id));
                            }
                          }),
                  ),
                  _button(
                    tr('启用所选'),
                    _canManage && enable.isNotEmpty
                        ? () => _applyBatch(enable, true)
                        : null,
                  ),
                  _button(
                    tr('禁用所选'),
                    _canManage && disable.isNotEmpty
                        ? () => _applyBatch(disable, false)
                        : null,
                  ),
                ],
              ),
            ),
            FocusRing(
              radius: 20,
              child: IconButton(
                tooltip: tr('完成'),
                onPressed: () => setState(() => _selected = null),
                icon: const Icon(Icons.done_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _visible();
    final available = shown.where(_available).toList();
    final television = AppScope.of(context).television;
    final selection = _admin ? _selected : null;
    final reorderable =
        !television && _admin && selection == null && shown.length > 1;
    final indexes = {
      for (final (index, module) in shown.indexed) module.id: index,
    };
    int? findIndex(Key key) =>
        key is ValueKey<String> ? indexes[key.value] : null;
    Widget row(BuildContext context, int index) {
      final module = shown[index];
      final available = _available(module);
      final update = widget.updates[module.id];
      final enabled = available && _store.sourceEnabled(module.id);
      final toggle = _canManage && available;
      final key = ValueKey(module.id);
      final base = _ModuleRow(
        key: reorderable ? null : key,
        module: module,
        update: update,
        available: available,
        enabled: enabled,
        selected: selection?.contains(module.id),
        onOpen: () => widget.onOpen(module, update),
        onToggle: toggle
            ? (value) => widget.onSetEnabled([module], value)
            : null,
        onSelect: selection == null || !toggle
            ? null
            : (value) => setState(() {
                if (value) {
                  selection.add(module.id);
                } else {
                  selection.remove(module.id);
                }
              }),
      );
      return reorderable
          ? ReorderableDelayedDragStartListener(
              key: key,
              index: index,
              enabled: _canManage,
              child: base,
            )
          : base;
    }

    final list = CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: television
              ? const EdgeInsets.fromLTRB(24, 8, televisionInset, 0)
              : const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverToBoxAdapter(
            child: _header(
              shown.length,
              available.isNotEmpty,
              selecting: selection != null,
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            8,
            0,
            television ? televisionInset : 8,
            24,
          ),
          sliver: shown.isEmpty
              ? SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(tr('没有匹配的站源')),
                  ),
                )
              : reorderable
              ? SliverReorderableList(
                  itemCount: shown.length,
                  itemBuilder: row,
                  onReorderItem: (from, to) => _reorder(shown, from, to),
                  proxyDecorator: (child, _, _) => Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    elevation: 4,
                    child: child,
                  ),
                )
              : SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: row,
                  findChildIndexCallback: findIndex,
                ),
        ),
      ],
    );
    return Column(
      children: [
        Expanded(child: list),
        if (selection != null) _batchBar(available, selection),
      ],
    );
  }
}

class _ModuleRow extends StatelessWidget {
  const _ModuleRow({
    super.key,
    required this.module,
    required this.update,
    required this.available,
    required this.enabled,
    required this.selected,
    required this.onOpen,
    required this.onToggle,
    required this.onSelect,
  });

  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool available;
  final bool enabled;
  final bool? selected;
  final VoidCallback onOpen;
  final ValueChanged<bool>? onToggle;
  final ValueChanged<bool>? onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final title = Text(
      module.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final subtitle = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: [
              module.id,
              if (module.version.isNotEmpty) module.version,
              if (module.adult) tr('限制级'),
            ].join(' · '),
          ),
          if (!available)
            TextSpan(
              text: ' · ${tr('不可用')}',
              style: TextStyle(color: colors.error),
            )
          else if (update case final update?)
            TextSpan(
              text: ' · ${tr('可更新到 {0}', [update.version])}',
              style: TextStyle(color: colors.primary),
            ),
          if (available && television)
            TextSpan(text: ' · ${enabled ? tr('已启用') : tr('已禁用')}'),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    return Column(
      children: [
        if (selected case final selected?)
          TileFocus(
            builder: (focusNode) => CheckboxListTile(
              focusNode: focusNode,
              value: selected,
              selected: selected,
              title: title,
              subtitle: subtitle,
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: onSelect == null
                  ? null
                  : (value) => onSelect!(value == true),
            ),
          )
        else
          TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              title: title,
              subtitle: subtitle,
              onTap: onOpen,
              trailing: television
                  ? const Icon(Icons.chevron_right_rounded)
                  : Semantics(
                      label: module.name,
                      child: Switch(value: enabled, onChanged: onToggle),
                    ),
            ),
          ),
        const Divider(height: 1, indent: 16, endIndent: 16),
      ],
    );
  }
}
