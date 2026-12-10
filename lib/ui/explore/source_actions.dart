import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_organization.dart';
import '../app_scope.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  if (!store.canBrowse) return;
  final sources = store.sources;
  final searchable = sources.length >= 8 && !AppScope.of(anchor).television;
  final sections = groupSourceItems(
    sources,
    idOf: (site) => site.id,
    isAdult: (site) => site.adult,
    pinned: store.pinnedSources,
    customGroupOf: store.sourceGroupOf,
    builtInGroupOf: (id) => SourceSite.byId(id).groupLabel,
  );
  final grouped =
      sections.length > 1 ||
      sections.keys.any(
        (key) =>
            key.kind == SourceSectionKind.pinned ||
            key.kind == SourceSectionKind.named,
      );
  final value = await showChoicePanel<String>(
    context: anchor,
    title: tr('全部站源'),
    options: [
      for (final section in sections.entries)
        for (final source in section.value)
          ChoiceOption(
            source.id,
            source.name,
            pinned: section.key.kind == SourceSectionKind.pinned,
            group: grouped ? sourceSectionTitle(section.key) : null,
            groupKey: grouped ? section.key : null,
            searchKeywords: searchable
                ? sourceSearchKeywords(source.name, [
                    source.id,
                    source.description,
                    store.sourceGroupOf(source.id),
                    source.groupLabel,
                  ])
                : null,
          ),
    ],
    selected: store.source,
    grid: ChoiceGrid.sources,
    searchable: searchable,
    action: store.profile.admin
        ? (
            label: tr('管理站源'),
            icon: Icons.tune_rounded,
            onPressed: () =>
                openPage<void>(anchor, (_) => ModulesPage(store: store)),
          )
        : null,
  );
  if (value == null || value == store.source) return;
  try {
    await store.setSource(value);
  } catch (_) {
    if (!anchor.mounted) return;
    ScaffoldMessenger.maybeOf(
      anchor,
    )?.showSnackBar(SnackBar(content: Text(tr('未能切换站源，请重试'))));
  }
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query),
);
