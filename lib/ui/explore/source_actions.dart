import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import 'source_picker_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  if (!store.canBrowse || store.sources.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(anchor);
  final epoch = store.profileEpoch;
  final form = AppScope.formFactorOf(anchor);
  final value = await showChoiceModal<String>(
    context: anchor,
    grid: ChoiceGrid.sources,
    builder: (_) => SourcePickerPanel(
      store: store,
      form: form,
      messenger: messenger,
      onManage: () {
        if (!anchor.mounted || !store.profile.admin || store.locked) return;
        openPage<void>(anchor, (_) => ModulesPage(store: store));
      },
    ),
  );
  if (value == null ||
      value == store.source ||
      !store.canBrowse ||
      epoch != store.profileEpoch ||
      !store.allowsSource(value)) {
    return;
  }
  try {
    await store.setSource(value);
  } catch (_) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(tr('未能切换站源，请重试'))));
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
