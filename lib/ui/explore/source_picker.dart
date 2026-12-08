import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/source_filters.dart';

Future<String?> showSourcePicker(
  BuildContext context,
  LocalStore store, {
  required VoidCallback onManage,
}) {
  Widget panel(BuildContext context) =>
      _SourcePicker(store: store, onManage: onManage);
  return switch (AppScope.formFactorOf(context)) {
    FormFactor.phone => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      builder: (context) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(height: 540, child: panel(context)),
        ),
      ),
    ),
    FormFactor.pad || FormFactor.window => showAnchoredPanel<String>(
      context: context,
      width: 440,
      builder: (context) => SizedBox(height: 540, child: panel(context)),
    ),
    FormFactor.television => showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (context, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          elevation: 8,
          child: SizedBox(
            width: 440,
            height: double.infinity,
            child: SafeArea(child: panel(context)),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      ),
    ),
  };
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker({required this.store, required this.onManage});
  final LocalStore store;
  final VoidCallback onManage;

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  final _query = TextEditingController();
  var _rating = SourceRatingFilter.all;
  var _moving = false;

  LocalStore get _store => widget.store;
  bool get _admin => _store.profile.admin && !_store.locked;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _move(List<SourceSite> visible, int from, int to) async {
    if (!_admin || _moving || from == to) return;
    setState(() => _moving = true);
    try {
      await saveSetting(
        context,
        () =>
            _store.moveSource([for (final site in visible) site.id], from, to),
      );
    } finally {
      if (mounted) setState(() => _moving = false);
    }
  }

  Widget _header(List<SourceSite> visible, int total) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Column(
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(tr('全部站源'), style: theme.textTheme.titleLarge),
              ),
              if (_admin)
                FocusRing(
                  radius: 20,
                  child: IconButton(
                    tooltip: tr('管理站源'),
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onManage();
                    },
                    icon: const Icon(Icons.tune_rounded),
                  ),
                ),
              FocusRing(
                radius: 20,
                child: IconButton(
                  tooltip: tr('关闭'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ],
          ),
          SourceSearchField(
            controller: _query,
            onChanged: () => setState(() {}),
            letterKeyboard: _store.televisionKeyboard,
          ),
          Row(
            children: [
              SourceFilterMenu(
                value: _rating,
                options: SourceRatingFilter.values,
                label: (value) => value.label,
                onChanged: (value) => setState(() => _rating = value),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('显示 {0}/{1} 个站源', [visible.length, total]),
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) {
      final sources = _store.sources;
      final current = _store.source;
      final visible = [
        for (final site in sources)
          if (_rating.matches(site.adult) &&
              (matchesSource(site.name, site.id, _query.text) ||
                  site.groupLabel.isNotEmpty &&
                      matchesSource(site.groupLabel, site.group, _query.text)))
            site,
      ];
      final television = AppScope.of(context).television;
      final sort = _admin && visible.length > 1;
      final drag = sort && !television;
      final indexes = {
        for (final (index, site) in visible.indexed) site.id: index,
      };
      int? findIndex(Key key) =>
          key is ValueKey<String> ? indexes[key.value] : null;
      Widget row(BuildContext context, int index) {
        final site = visible[index];
        final selected = site.id == current;
        final key = ValueKey(site.id);
        final tile = TileFocus(
          key: drag ? null : key,
          builder: (focusNode) => ListTile(
            focusNode: focusNode,
            autofocus: television && selected,
            selected: selected,
            title: Text(
              site.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [site.id, if (site.adult) tr('限制级')].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            leading: Icon(
              selected ? Icons.check_circle_rounded : Icons.public_rounded,
            ),
            trailing: drag
                ? Tooltip(
                    message: tr('长按拖动排序'),
                    triggerMode: TooltipTriggerMode.manual,
                    child: const SizedBox.square(
                      dimension: 44,
                      child: Icon(Icons.drag_handle_rounded),
                    ),
                  )
                : sort
                ? FocusRing(
                    radius: 20,
                    child: PopupMenuButton<int>(
                      tooltip: tr('排序'),
                      enabled: !_moving,
                      onSelected: (to) => _move(visible, index, to),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: index - 1,
                          enabled: index > 0,
                          child: Text(tr('上移')),
                        ),
                        PopupMenuItem(
                          value: index + 1,
                          enabled: index < visible.length - 1,
                          child: Text(tr('下移')),
                        ),
                      ],
                    ),
                  )
                : null,
            onTap: () => Navigator.pop(context, site.id),
          ),
        );
        return drag
            ? ReorderableDelayedDragStartListener(
                key: key,
                index: index,
                enabled: !_moving,
                child: tile,
              )
            : tile;
      }

      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: _header(visible, sources.length)),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            sliver: visible.isEmpty
                ? SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(tr('没有匹配的站源')),
                    ),
                  )
                : drag
                ? SliverReorderableList(
                    itemCount: visible.length,
                    itemBuilder: row,
                    onReorderItem: (from, to) => _move(visible, from, to),
                    proxyDecorator: (child, _, _) => Material(
                      color: Theme.of(context).colorScheme.surfaceContainerHigh,
                      elevation: 4,
                      child: child,
                    ),
                  )
                : SliverList.builder(
                    itemCount: visible.length,
                    itemBuilder: row,
                    findChildIndexCallback: findIndex,
                  ),
          ),
        ],
      );
    },
  );
}
