import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../explore_feed.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/glass_surface.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';

class ExploreFilters extends StatelessWidget {
  const ExploreFilters({super.key, required this.explore});
  final ExploreFeed explore;

  Future<String?> _pick(
    BuildContext context,
    String title,
    List<CineChoice<String>> choices,
    String selected, {
    String? searchHint,
  }) => AppScope.of(context).television
      ? showChoicePanel<String>(
          context: context,
          title: title,
          options: [
            for (final choice in choices)
              ChoiceOption(choice.value, choice.label),
          ],
          selected: selected,
          grid: ChoiceGrid.categories,
        )
      : showCineChoices(
          context,
          title: title,
          choices: choices,
          selected: selected,
          searchHint: searchHint,
        );

  Future<void> _pickFilter(BuildContext context, CatalogFilter filter) async {
    final selection = explore.selection.id;
    final source = explore.source;
    final value = await _pick(
      context,
      filter.name,
      [
        if (explore.selectedFilters.containsKey(filter.key) &&
            !filter.options.any((option) => option.value.isEmpty))
          CineChoice('', tr('全部')),
        for (final option in filter.options)
          CineChoice(option.value, option.name),
      ],
      explore.selectedFilters[filter.key] ?? '',
      searchHint: '${tr('筛选')} · ${filter.name}',
    );
    if (context.mounted &&
        value != null &&
        explore.source == source &&
        explore.selection.id == selection) {
      explore.setFilters({...explore.selectedFilters, filter.key: value});
    }
  }

  Future<void> _editFilters(BuildContext context) async {
    final selection = explore.selection;
    final source = explore.source;
    final draft = {...explore.selectedFilters};
    final result = await showGlassBottomSheet<Map<String, String>>(
      context: context,
      useRootNavigator: true,
      builder: (panel) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(tr('筛选'), style: Theme.of(context).textTheme.titleLarge),
                for (final filter in selection.filters) ...[
                  Semantics(header: true, child: Text(filter.name)),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in filter.options)
                        ChoiceChip(
                          label: Text(option.name),
                          selected: (draft[filter.key] ?? '') == option.value,
                          onSelected: (selected) => update(() {
                            if (!selected || option.value.isEmpty) {
                              draft.remove(filter.key);
                            } else {
                              draft[filter.key] = option.value;
                            }
                          }),
                        ),
                    ],
                  ),
                ],
                Row(
                  children: [
                    TextButton(
                      onPressed: () => update(draft.clear),
                      child: Text(tr('重置')),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => Navigator.pop(panel, draft),
                      child: Text(tr('应用')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (context.mounted &&
        result != null &&
        explore.source == source &&
        explore.selection.id == selection.id) {
      explore.setFilters(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final leaves = explore.leaves;
    final filters = explore.selection.filters;
    if (leaves.isEmpty && filters.isEmpty) return const SizedBox.shrink();
    Widget pill({
      required String label,
      required VoidCallback onPressed,
      bool selected = false,
    }) => FocusRing(
      radius: 999,
      child: CineFilterPill(
        label: label,
        selected: selected,
        onPressed: onPressed,
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        spacing: 8,
        children: [
          if (leaves.isNotEmpty && AppScope.of(context).television)
            pill(
              label: explore.selection.name,
              onPressed: () async {
                final parent = explore.child.id;
                final source = explore.source;
                final value = await _pick(context, explore.child.name, [
                  for (final leaf in leaves)
                    CineChoice(
                      leaf.id,
                      leaf.id == parent ? tr('全部') : leaf.name,
                    ),
                ], explore.selection.id);
                if (context.mounted &&
                    value != null &&
                    explore.source == source &&
                    explore.child.id == parent) {
                  explore.selectLeaf(value);
                }
              },
            )
          else
            for (final leaf in leaves)
              pill(
                label: leaf.id == explore.child.id ? tr('全部') : leaf.name,
                selected: explore.selection.id == explore.selectionFor(leaf).id,
                onPressed: () => explore.selectLeaf(leaf.id),
              ),
          for (final filter in filters)
            pill(
              label: [
                filter.name,
                if (explore.selectedFilters[filter.key] case final value?)
                  ?filter.options
                      .where(
                        (option) =>
                            option.value == value && option.name.isNotEmpty,
                      )
                      .firstOrNull
                      ?.name,
              ].join(' · '),
              selected: explore.selectedFilters.containsKey(filter.key),
              onPressed: () => _pickFilter(context, filter),
            ),
          if (filters.isNotEmpty && !AppScope.of(context).television)
            pill(label: tr('筛选'), onPressed: () => _editFilters(context)),
          if (explore.selectedFilters.isNotEmpty)
            pill(
              label: tr('重置'),
              onPressed: () => explore.setFilters(const {}),
            ),
        ],
      ),
    );
  }
}
