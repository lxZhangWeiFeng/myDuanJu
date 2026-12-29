import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import 'module_install.dart';

Future<void> installLocalModuleZips(
  BuildContext context,
  AppRepository repository,
  LocalStore store, {
  required bool multiSource,
  required Future<void> Function(SourceModule) onSingle,
  required ValueChanged<SourceModule> onDetails,
}) async {
  final epoch = store.profileEpoch;
  bool authorized() =>
      !store.locked && store.profile.admin && store.profileEpoch == epoch;
  if (!authorized()) return;
  final List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
    }
    rethrow;
  }
  if (files.isEmpty || !context.mounted || !authorized()) return;
  const limit = 400;
  if (files.length > limit) {
    throw AppFailure(tr('一次最多选择 {0} 个 ZIP 文件', [limit]));
  }
  final items = <ModuleBundleItem>[];
  try {
    for (final file in files) {
      if (!context.mounted || !authorized()) return;
      try {
        await withPickedZip(file, (location) async {
          if (!context.mounted || !authorized()) return;
          if (multiSource) {
            final candidates = await repository.prepareModuleBundle(location);
            for (final candidate in candidates) {
              final name = files.length == 1
                  ? candidate.path
                  : '${file.name} / ${candidate.path}';
              items.add(
                ModuleBundleItem(
                  name,
                  candidate.module,
                  candidate.error,
                  id: candidate.id,
                ),
              );
            }
          } else {
            final module = await repository.prepareModule(file: location);
            items.add(ModuleBundleItem(file.name, module, ''));
          }
        }, limit: (multiSource ? 64 : 8) * 1024 * 1024);
      } catch (error) {
        if (!context.mounted || !authorized()) return;
        if (files.length == 1) rethrow;
        items.add(ModuleBundleItem(file.name, null, error.toString()));
      }
      if (items.length > limit) {
        throw AppFailure(tr('一次最多预览 {0} 个站源，请分批导入', [limit]));
      }
    }
    if (!context.mounted || !authorized()) return;
    if (!multiSource && files.length == 1) {
      await onSingle(items.single.module!);
      return;
    }
    final preview = moduleImportPreview(items);
    final selected = await showDialog<List<SourceModule>>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => _BundleSelection(
        items: preview,
        onDetails: onDetails,
        selectAll: !multiSource,
      ),
    );
    if (selected == null || !context.mounted || !authorized()) return;

    final notices = <String>[];
    var installed = 0;
    var failed = 0;
    for (final module in selected) {
      if (!authorized() || !context.mounted) return;
      try {
        final warning = await applyModuleInstall(repository, store, module);
        installed++;
        if (warning != null) notices.add(warning);
      } catch (error) {
        failed++;
        notices.add(tr('{0}：{1}', [module.name, error]));
      }
    }
    if (!context.mounted || !authorized()) return;
    final summary = tr('已安装 {0} 个站源', [installed]);
    if (notices.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(summary)));
    } else {
      await showDialog<void>(
        context: context,
        animationStyle: cineDialogAnimation(context),
        builder: (dialog) {
          final title = tr('安装结果');
          final content = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(
                [
                  summary,
                  if (failed > 0) tr('{0} 个失败', [failed]),
                ].join(tr('，')),
              ),
              for (final notice in notices) Text(notice),
            ],
          );
          void close() => Navigator.pop(dialog);
          return useCineUi(dialog)
              ? CineDialogPanel(
                  title: title,
                  body: content,
                  actions: [
                    CineActionPill(
                      autofocus: true,
                      label: tr('关闭'),
                      onPressed: close,
                    ),
                  ],
                )
              : AlertDialog(
                  title: Text(title),
                  content: SingleChildScrollView(child: content),
                  actions: [
                    FocusRing(
                      radius: 20,
                      child: TextButton(
                        autofocus: true,
                        onPressed: close,
                        child: Text(tr('关闭')),
                      ),
                    ),
                  ],
                );
        },
      );
    }
  } finally {
    try {
      await repository.discardModulePackages([
        for (final item in items)
          if (item.module case final module?) module.token,
      ]);
    } catch (_) {}
  }
}

Future<T> withPickedZip<T>(
  PlatformFile file,
  Future<T> Function(String) read, {
  int limit = 64 * 1024 * 1024,
}) async {
  if (file.path case final location?) {
    return read(location);
  }
  if ((file.lengthSync() ?? 0) > limit) {
    throw AppFailure(tr('安装包过大或无法读取'));
  }
  final cache = await getApplicationCacheDirectory();
  final folder = await cache.createTemp('module-bundle-');
  try {
    final location = path.join(folder.path, 'bundle.zip');
    final output = await File(location).open(mode: FileMode.write);
    try {
      var total = 0;
      await for (final bytes in file.readAsByteStream()) {
        total += bytes.length;
        if (total > limit) throw AppFailure(tr('安装包过大或无法读取'));
        await output.writeFrom(bytes);
      }
    } finally {
      await output.close();
    }
    return await read(location);
  } finally {
    try {
      await folder.delete(recursive: true);
    } catch (_) {}
  }
}

class _BundleSelection extends StatefulWidget {
  const _BundleSelection({
    required this.items,
    required this.onDetails,
    required this.selectAll,
  });
  final bool selectAll;
  final List<ModuleBundleItem> items;
  final ValueChanged<SourceModule> onDetails;

  @override
  State<_BundleSelection> createState() => _BundleSelectionState();
}

class _BundleSelectionState extends State<_BundleSelection> {
  late final _selected = <String>{
    if (widget.selectAll)
      for (final item in widget.items)
        if (item.module case final module?) module.id,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final modules = [for (final item in widget.items) ?item.module];
    final allSelected =
        modules.isNotEmpty && _selected.length == modules.length;
    if (isAndroidUi(context)) {
      return _androidBundle(context, modules, allSelected);
    }
    return Dialog(
      constraints: const BoxConstraints(
        maxWidth: AppLayoutWidth.dialog,
        maxHeight: 640,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                Text(tr('选择要安装的站源'), style: theme.textTheme.titleLarge),
                Text(
                  tr('请仅安装信任来源的模块'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Row(
                  children: [
                    Expanded(child: Text(tr('已选 {0} 个', [_selected.length]))),
                    FocusRing(
                      radius: 20,
                      child: TextButton(
                        onPressed: modules.isEmpty
                            ? null
                            : () => setState(() {
                                if (allSelected) {
                                  _selected.clear();
                                } else {
                                  _selected.addAll(modules.map((m) => m.id));
                                }
                              }),
                        child: Text(allSelected ? tr('取消全选') : tr('全选')),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: widget.items.length,
              itemBuilder: (context, index) => _item(widget.items[index]),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FocusRing(
                    radius: 20,
                    child: TextButton(
                      autofocus: true,
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr('取消')),
                    ),
                  ),
                  FocusRing(
                    radius: 20,
                    child: FilledButton.icon(
                      onPressed: _selected.isEmpty
                          ? null
                          : () => Navigator.pop(context, [
                              for (final module in modules)
                                if (_selected.contains(module.id)) module,
                            ]),
                      icon: const Icon(Icons.download_rounded),
                      label: Text(tr('安装所选')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _androidBundle(
    BuildContext context,
    List<SourceModule> modules,
    bool all,
  ) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final height = math.min(widget.items.length * 82.0 * scale, 390.0);
    return CineDialogPanel(
      title: tr('选择要安装的站源'),
      scrollable: false,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          CineNotice(
            message: tr('请仅安装信任来源的模块'),
            icon: Icons.verified_user_outlined,
          ),
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text(
                  tr('已选 {0} 个', [_selected.length]),
                  style: AppDesign.of(context).meta,
                ),
              ),
              CineFilterPill(
                label: all ? tr('取消全选') : tr('全选'),
                onPressed: modules.isEmpty
                    ? null
                    : () => setState(() {
                        all
                            ? _selected.clear()
                            : _selected.addAll(
                                modules.map((module) => module.id),
                              );
                      }),
              ),
            ],
          ),
          if (widget.items.isNotEmpty)
            Flexible(
              child: SizedBox(
                height: height,
                child: ListView.separated(
                  primary: false,
                  itemCount: widget.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, index) =>
                      _androidBundleItem(context, widget.items[index]),
                ),
              ),
            ),
        ],
      ),
      actions: [
        CineFilterPill(
          label: tr('取消'),
          onPressed: () => Navigator.pop(context),
        ),
        CineActionPill(
          label: tr('安装所选'),
          icon: Icons.download_rounded,
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, [
                  for (final module in modules)
                    if (_selected.contains(module.id)) module,
                ]),
        ),
      ],
    );
  }

  Widget _androidBundleItem(BuildContext context, ModuleBundleItem item) {
    final module = item.module;
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    if (module == null) {
      return CineNotice(
        message: tr('{0}：{1}', [item.path, tr(item.error)]),
        warning: true,
      );
    }
    final checked = _selected.contains(module.id);
    final version = module.version.isEmpty ? tr('未标注') : module.version;
    return CineGroupedCard(
      padding: const EdgeInsets.all(6),
      borderColor: checked ? colors.primary : null,
      child: Row(
        spacing: 4,
        children: [
          Expanded(
            child: CinePressable(
              expand: true,
              checked: checked,
              haptic: CineHaptic.selection,
              onTap: () => setState(() {
                if (!_selected.remove(module.id)) _selected.add(module.id);
              }),
              child: Row(
                spacing: 6,
                children: [
                  Icon(
                    checked
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded,
                    size: CineIconSize.regular,
                    color: checked ? colors.primary : design.textSecondary,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          module.name,
                          style: design.cardTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          item.path,
                          style: design.meta,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            CineBadge(label: module.id),
                            CineBadge(
                              label: module.installed
                                  ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
                                  : version,
                            ),
                            if (module.adult)
                              CineBadge(
                                label: tr('限制级'),
                                icon: Icons.warning_amber_rounded,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          CineRoundAction(
            icon: Icons.info_outline_rounded,
            label: tr('模块详情'),
            onPressed: () => widget.onDetails(module),
          ),
        ],
      ),
    );
  }

  Widget _item(ModuleBundleItem item) {
    final module = item.module;
    final colors = Theme.of(context).colorScheme;
    if (module == null) {
      return ListTile(
        leading: Icon(Icons.error_outline_rounded, color: colors.error),
        title: Text(item.path, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(tr(item.error)),
      );
    }
    final version = module.version.isEmpty ? tr('未标注') : module.version;
    return Row(
      children: [
        Expanded(
          child: TileFocus(
            builder: (focusNode) => CheckboxListTile(
              focusNode: focusNode,
              value: _selected.contains(module.id),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                module.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  module.id,
                  if (module.installed)
                    '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
                  else
                    version,
                  if (module.adult) tr('限制级'),
                  item.path,
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onChanged: (value) => setState(() {
                if (value == true) {
                  _selected.add(module.id);
                } else {
                  _selected.remove(module.id);
                }
              }),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: FocusRing(
            radius: 20,
            child: IconButton(
              tooltip: tr('模块详情'),
              icon: const Icon(Icons.info_outline_rounded),
              onPressed: () => widget.onDetails(module),
            ),
          ),
        ),
      ],
    );
  }
}
