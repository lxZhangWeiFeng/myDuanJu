import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import 'source_picker.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  final epoch = store.profileEpoch;
  final value = await showSourcePicker(
    anchor,
    store,
    onManage: () {
      if (anchor.mounted && store.profile.admin && !store.locked) {
        openPage<void>(anchor, (_) => ModulesPage(store: store));
      }
    },
  );
  if (value == null || store.profileEpoch != epoch || value == store.source) {
    return;
  }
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
