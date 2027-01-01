import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_quick_sheets.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import 'copy_feedback.dart';
import 'cover_image.dart';
import 'cover_viewer.dart';
import 'focus_ring.dart';
import 'follow_button.dart';

enum _QuickAction { follow, cover, copy, aggregate }

List<_QuickAction> _visibleActions(Drama drama, bool canSearch) => [
  for (final action in _QuickAction.values)
    if ((!drama.isCollection ||
            action == _QuickAction.cover ||
            action == _QuickAction.copy) &&
        (action != _QuickAction.aggregate || canSearch))
      action,
];

Future<void> showDramaQuickActions(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  VoidCallback? onAggregateSearch,
}) async {
  final epoch = store.profileEpoch;
  bool allowed() =>
      store.profileEpoch == epoch &&
      store.canBrowse &&
      store.allowsSource(drama.source);
  bool canSearch() =>
      onAggregateSearch != null &&
      drama.title.trim().isNotEmpty &&
      store.sources.length > 1;
  if (!allowed()) return;

  final form = AppScope.formFactorOf(context);
  Widget televisionContent(BuildContext panel) => ListenableBuilder(
    listenable: Listenable.merge([
      store.sessionListenable,
      store.sourceListenable,
      store.followListenable,
    ]),
    builder: (context, _) => allowed()
        ? _QuickMenu(
            drama: drama,
            followed: store.isFavorite(drama.id),
            canSearch: canSearch(),
            onSelect: (action) => Navigator.pop(panel, action),
          )
        : Text(tr('当前用户没有此操作权限')),
  );

  final action = await showCineQuickActions<_QuickAction>(
    context: context,
    title: tr('剧集快捷操作'),
    form: form,
    televisionBuilder: televisionContent,
    builder: (panel) => ListenableBuilder(
      listenable: Listenable.merge([
        store.sessionListenable,
        store.sourceListenable,
        store.followListenable,
      ]),
      builder: (context, _) => !allowed()
          ? Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(tr('当前用户没有此操作权限')),
            )
          : CineDramaSheet(
              title: tr('剧集快捷操作'),
              drama: drama,
              items: [
                for (final (index, option) in _visibleActions(
                  drama,
                  canSearch(),
                ).indexed)
                  _cineAction(
                    option,
                    store.isFavorite(drama.id),
                    () => Navigator.pop(panel, option),
                    autofocus: index == 0,
                  ),
              ],
            ),
    ),
  );
  if (action == null || !context.mounted || !allowed()) return;
  switch (action) {
    case _QuickAction.follow:
      await quickFollow(context, store, drama);
    case _QuickAction.cover:
      await showCoverViewer(context, drama);
    case _QuickAction.copy:
      await copyWithFeedback(context, drama.title, tr('已复制剧名'));
    case _QuickAction.aggregate:
      if (canSearch()) onAggregateSearch?.call();
  }
}

Widget _cineAction(
  _QuickAction action,
  bool followed,
  VoidCallback onPressed, {
  required bool autofocus,
}) {
  final (icon, label) = _item(action, followed);
  return CineMenuItem(
    icon: icon,
    label: label,
    onPressed: onPressed,
    autofocus: autofocus,
  );
}

(IconData, String) _item(_QuickAction action, bool followed) =>
    switch (action) {
      _QuickAction.follow =>
        followed
            ? (Icons.bookmark_remove_rounded, tr('取消追剧'))
            : (Icons.bookmark_add_rounded, tr('追剧')),
      _QuickAction.cover => (Icons.fullscreen_rounded, tr('查看高清封面')),
      _QuickAction.copy => (Icons.copy_rounded, tr('复制剧名')),
      _QuickAction.aggregate => (Icons.travel_explore_rounded, tr('跨站源搜索此剧')),
    };

class _QuickMenu extends StatelessWidget {
  const _QuickMenu({
    required this.drama,
    required this.followed,
    required this.canSearch,
    required this.onSelect,
  });

  final Drama drama;
  final bool followed;
  final bool canSearch;
  final ValueChanged<_QuickAction> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = SourceSite.byId(drama.source).name;
    final episodes = drama.episodes > 0
        ? tr('共 {0} 集', [drama.episodes])
        : tr('集数未知');
    final actions = _visibleActions(drama, canSearch);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Row(
            spacing: 12,
            children: [
              ExcludeSemantics(
                child: SizedBox(
                  width: 48,
                  height: 64,
                  child: DramaCover(
                    drama: drama,
                    radius: 8,
                    details: false,
                    exploreBlur: true,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        drama.title,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      [
                        source,
                        if (drama.isCollection) ...[
                          if (drama.remark.isNotEmpty) drama.remark,
                        ] else
                          episodes,
                      ].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        for (final (index, action) in actions.indexed)
          _tile(action, autofocus: index == 0),
      ],
    );
  }

  Widget _tile(_QuickAction action, {required bool autofocus}) {
    final (icon, label) = _item(action, followed);
    return FocusRing(
      radius: 12,
      child: ListTile(
        minTileHeight: 48,
        autofocus: autofocus,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CineRadius.radiusControl),
        ),
        leading: Icon(icon),
        title: Text(label),
        onTap: () => onSelect(action),
      ),
    );
  }
}
