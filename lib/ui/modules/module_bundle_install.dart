import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../widgets/focus_ring.dart';
import 'module_install.dart';

Future<void> installLocalModuleBundle(
  BuildContext context,
  AppRepository repository,
  LocalStore store, {
  required ValueChanged<SourceModule> onDetails,
}) async {
  final epoch = store.profileEpoch;
  bool authorized() =>
      !store.locked && store.profile.admin && store.profileEpoch == epoch;

  final PlatformFile? file;
  try {
    file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器'));
    }
    rethrow;
  }
  if (file == null || !context.mounted || !authorized()) return;
  final items = await _prepareBundle(repository, file);
  try {
    if (!context.mounted || !authorized()) return;
    final selected = await showDialog<List<SourceModule>>(
      context: context,
      builder: (_) => _BundleSelection(items: items, onDetails: onDetails),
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
        builder: (dialog) => AlertDialog(
          title: Text(tr('安装结果')),
          content: SingleChildScrollView(
            child: Column(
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
            ),
          ),
          actions: [
            FocusRing(
              radius: 20,
              child: TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog),
                child: Text(tr('关闭')),
              ),
            ),
          ],
        ),
      );
    }
  } finally {
    if (authorized()) {
      try {
        await repository.discardModulePackages([
          for (final item in items)
            if (item.module case final module?) module.token,
        ]);
      } catch (_) {}
    }
  }
}

Future<List<ModuleBundleItem>> _prepareBundle(
  AppRepository repository,
  PlatformFile file,
) async {
  if (file.path case final location?) {
    return repository.prepareModuleBundle(location);
  }
  const limit = 64 * 1024 * 1024;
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
    return await repository.prepareModuleBundle(location);
  } finally {
    try {
      await folder.delete(recursive: true);
    } catch (_) {}
  }
}

class _BundleSelection extends StatefulWidget {
  const _BundleSelection({required this.items, required this.onDetails});
  final List<ModuleBundleItem> items;
  final ValueChanged<SourceModule> onDetails;

  @override
  State<_BundleSelection> createState() => _BundleSelectionState();
}

class _BundleSelectionState extends State<_BundleSelection> {
  final _selected = <String>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final modules = [for (final item in widget.items) ?item.module];
    final allSelected = _selected.length == modules.length;
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 580, maxHeight: 640),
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
