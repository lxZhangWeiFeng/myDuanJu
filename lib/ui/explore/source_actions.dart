import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/glass_surface.dart';
import '../app_scope.dart';
import '../modules/module_uninstall.dart';
import '../theme/app_design.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';
import 'source_picker_panel.dart';
import 'source_quick_sheet.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  if (!store.canBrowse || store.sources.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(anchor);
  final epoch = store.profileEpoch;
  final form = AppScope.formFactorOf(anchor);
  final sheet = isCompactUi(anchor);
  Widget panel(BuildContext _) => SourcePickerPanel(
    store: store,
    form: form,
    sheet: sheet,
    messenger: messenger,
    onManage: () => openSourceManager(anchor, store),
  );
  final value = sheet
      ? await showGlassBottomSheet<String>(
          context: anchor,
          useRootNavigator: true,
          enableDrag: false,
          constraints: const BoxConstraints(maxWidth: AppLayoutWidth.readable),
          builder: panel,
        )
      : form == FormFactor.television
      ? await showChoiceModal<String>(
          context: anchor,
          grid: ChoiceGrid.sources,
          builder: panel,
        )
      : await showDialog<String>(
          context: anchor,
          builder: (dialog) => GlassDialog(
            padding: const EdgeInsets.only(top: 16),
            constraints: BoxConstraints(
              minWidth: 280,
              maxWidth: AppLayoutWidth.readable,
              maxHeight: MediaQuery.sizeOf(dialog).height * .78,
            ),
            child: panel(dialog),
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

void openSourceManager(BuildContext context, LocalStore store) {
  if (!context.mounted || !store.profile.admin || store.locked) return;
  openPage<void>(context, (_) => ModulesPage(store: store));
}

Future<void> openSourceQuickActions(
  BuildContext context,
  LocalStore store,
  SourceSite source,
) async {
  final epoch = store.profileEpoch;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final action = await showSourceQuickActions(
    context,
    store,
    source,
    form: AppScope.formFactorOf(context),
  );
  if (!context.mounted ||
      epoch != store.profileEpoch ||
      !store.profile.admin ||
      store.locked ||
      !store.allowsSource(source.id)) {
    return;
  }
  try {
    switch (action) {
      case SourceQuickAction.pin:
        await store.setSourcePinned(
          source.id,
          !store.isSourcePinned(source.id),
        );
      case SourceQuickAction.uninstall:
        await uninstallSourcesWithConfirm(context, store, [
          source,
        ], messenger: messenger);
      case null:
        break;
    }
  } catch (failure) {
    if (messenger == null ||
        !messenger.mounted ||
        epoch != store.profileEpoch) {
      return;
    }
    messenger.showSnackBar(
      SnackBar(content: Text(tr('站源操作失败：{0}', [failure]))),
    );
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
