import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../source_modules.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../settings/backup_progress.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';

const _moduleExportLimit = 400;

bool canExportModule(SourceModule module) =>
    module.error.isEmpty && module.runtime != 'python';

Future<void> exportLocalModuleBundle(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
  List<SourceModule> modules,
) async {
  final epoch = store.profileEpoch;
  bool authorized() =>
      !store.locked && store.profile.admin && store.profileEpoch == epoch;
  if (!authorized()) return;
  final selected = await showDialog<List<String>>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (_) => _ModuleExportSelection(
      modules: List.of(modules),
      enabled: {
        for (final module in modules)
          if (store.sourceEnabled(module.id)) module.id,
      },
    ),
  );
  if (selected == null ||
      selected.isEmpty ||
      !context.mounted ||
      !authorized()) {
    return;
  }
  final archive = await runBackupTask(
    context,
    tr('正在打包 {0} 个站源…', [selected.length]),
    () => repository.exportModuleBundle(selected),
  );
  if (!context.mounted || !authorized()) return;
  final date = DateTime.now().toIso8601String().substring(0, 10);
  final Uri? saved;
  try {
    saved = await FilePicker.saveFile(
      fileName: '$appSlug-modules-$date.zip',
      bytes: archive,
      mimeType: 'application/zip',
    );
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
    }
    rethrow;
  }
  if (saved == null || !context.mounted || !authorized()) return;
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(tr('已导出 {0} 个站源', [selected.length]))));
}

class _ModuleExportSelection extends StatefulWidget {
  const _ModuleExportSelection({required this.modules, required this.enabled});

  final List<SourceModule> modules;
  final Set<String> enabled;

  @override
  State<_ModuleExportSelection> createState() => _ModuleExportSelectionState();
}

class _ModuleExportSelectionState extends State<_ModuleExportSelection> {
  final _selected = <String>{};

  late final _exportable = widget.modules.where(canExportModule).toList();

  bool get _allSelected =>
      _exportable.isNotEmpty &&
      _selected.length == math.min(_moduleExportLimit, _exportable.length);

  bool _canToggle(SourceModule module) =>
      canExportModule(module) &&
      (_selected.contains(module.id) || _selected.length < _moduleExportLimit);

  void _toggle(SourceModule module) {
    if (!_canToggle(module)) return;
    setState(() {
      if (!_selected.remove(module.id)) _selected.add(module.id);
    });
  }

  void _selectAll() => setState(() {
    if (_allSelected) {
      _selected.clear();
    } else {
      _selected
        ..clear()
        ..addAll(
          _exportable.take(_moduleExportLimit).map((module) => module.id),
        );
    }
  });

  void _selectEnabled() => setState(() {
    _selected
      ..clear()
      ..addAll(
        _exportable
            .where((module) => widget.enabled.contains(module.id))
            .take(_moduleExportLimit)
            .map((module) => module.id),
      );
  });

  String _reason(SourceModule module) {
    if (module.runtime == 'python') {
      return tr('仅支持导出 JavaScript 站源');
    }
    if (module.error.isNotEmpty) {
      return tr('站源异常，无法导出：{0}', [module.error]);
    }
    return _canToggle(module) ? '' : tr('已达到单次导出上限');
  }

  void _confirm() {
    if (_selected.isEmpty) return;
    Navigator.pop(context, _selected.toList()..sort());
  }

  @override
  Widget build(BuildContext context) {
    if (isAndroidUi(context)) {
      return CineDialogPanel(
        title: tr('选择要导出的站源'),
        scrollable: false,
        body: _selectionList(android: true),
        actions: [
          CineFilterPill(
            autofocus: true,
            label: tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          CineActionPill(
            label: tr('导出所选'),
            icon: Icons.ios_share_rounded,
            onPressed: _selected.isEmpty ? null : _confirm,
          ),
        ],
      );
    }
    return Dialog(
      constraints: const BoxConstraints(
        maxWidth: AppLayoutWidth.dialog,
        maxHeight: 640,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Flexible(child: _selectionList(android: false)),
            Wrap(
              alignment: WrapAlignment.end,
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
                    onPressed: _selected.isEmpty ? null : _confirm,
                    icon: const Icon(Icons.ios_share_rounded),
                    label: Text(tr('导出所选')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _selectionList({required bool android}) => ListView.separated(
    primary: false,
    shrinkWrap: true,
    padding: EdgeInsets.zero,
    itemCount: widget.modules.length + 1,
    separatorBuilder: (_, index) => SizedBox(
      height: index == 0
          ? 8
          : android
          ? 6
          : 0,
    ),
    itemBuilder: (context, index) {
      if (index == 0) return _header(context, android: android);
      final module = widget.modules[index - 1];
      return android ? _androidItem(context, module) : _materialItem(module);
    },
  );

  Widget _header(BuildContext context, {required bool android}) {
    final notice = tr('仅导出站源清单与脚本，不包含账号与个人偏好');
    final limit = tr('一次最多导出 {0} 个站源，请分批导出', [_moduleExportLimit]);
    final allLabel = _allSelected ? tr('取消全选') : tr('全选');
    final enabled = _exportable.any(
      (module) => widget.enabled.contains(module.id),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (!android)
          Semantics(
            namesRoute: true,
            header: true,
            child: Text(
              tr('选择要导出的站源'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        if (android)
          CineNotice(message: notice, icon: Icons.privacy_tip_outlined)
        else
          Text(notice, style: Theme.of(context).textTheme.bodySmall),
        if (_exportable.length > _moduleExportLimit)
          if (android)
            CineNotice(message: limit, icon: Icons.info_outline_rounded)
          else
            Text(limit, style: Theme.of(context).textTheme.bodySmall),
        Semantics(
          liveRegion: true,
          child: Text(
            tr('已选 {0} 个', [_selected.length]),
            style: android ? AppDesign.of(context).meta : null,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (android) ...[
              CineFilterPill(
                label: allLabel,
                onPressed: _exportable.isEmpty ? null : _selectAll,
              ),
              CineFilterPill(
                label: tr('仅已启用'),
                onPressed: enabled ? _selectEnabled : null,
              ),
            ] else ...[
              FocusRing(
                radius: 20,
                child: TextButton(
                  onPressed: _exportable.isEmpty ? null : _selectAll,
                  child: Text(allLabel),
                ),
              ),
              FocusRing(
                radius: 20,
                child: TextButton(
                  onPressed: enabled ? _selectEnabled : null,
                  child: Text(tr('仅已启用')),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _materialItem(SourceModule module) {
    final reason = _reason(module);
    return TileFocus(
      builder: (focusNode) => CheckboxListTile(
        focusNode: focusNode,
        value: _selected.contains(module.id),
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(module.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            module.id,
            module.version.isEmpty ? tr('未标注') : module.version,
            widget.enabled.contains(module.id) ? tr('已启用') : tr('已停用'),
            if (reason.isNotEmpty) reason,
          ].join(' · '),
        ),
        onChanged: _canToggle(module) ? (_) => _toggle(module) : null,
      ),
    );
  }

  Widget _androidItem(BuildContext context, SourceModule module) {
    final checked = _selected.contains(module.id);
    final reason = _reason(module);
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final enabled = widget.enabled.contains(module.id) ? tr('已启用') : tr('已停用');
    final version = module.version.isEmpty ? tr('未标注') : module.version;
    return CineGroupedCard(
      padding: const EdgeInsets.all(6),
      borderColor: checked ? colors.primary : null,
      child: CinePressable(
        expand: true,
        checked: checked,
        haptic: CineHaptic.selection,
        semanticLabel: [
          module.name,
          module.id,
          version,
          enabled,
          if (reason.isNotEmpty) reason,
        ].join(' · '),
        onTap: _canToggle(module) ? () => _toggle(module) : null,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Row(
            spacing: 8,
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
                  spacing: 6,
                  children: [
                    Text(
                      module.name,
                      style: design.cardTitle.copyWith(
                        color: _canToggle(module) ? null : design.textSecondary,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        CineBadge(label: module.id),
                        CineBadge(label: version),
                        CineBadge(label: enabled),
                      ],
                    ),
                    if (reason.isNotEmpty) Text(reason, style: design.meta),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
