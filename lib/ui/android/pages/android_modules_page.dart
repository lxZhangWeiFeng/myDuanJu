part of '../../modules/modules_page.dart';

extension _AndroidModulePresentation on _ModulesPageState {
  Widget _androidModules(BuildContext context) => CinePageFrame(
    title: tr('站源模块'),
    back: true,
    busy: _busy,
    scrollKey: _activeTab,
    actions: [
      if (_activeTab == _ModulesTab.installed)
        SourceHealthButton(ids: _healthIds, iconOnly: true),
      if (_activeTab == _ModulesTab.online) ...[
        CineRoundAction(
          icon: Icons.rss_feed_rounded,
          label: tr('订阅源'),
          onPressed: _canInstall ? _manageRepositories : null,
        ),
        CineRoundAction(
          icon: Icons.refresh_rounded,
          label: tr('刷新'),
          onPressed: _indexLoading ? null : () => _loadIndex(force: true),
        ),
      ],
    ],
    ribbon: CineSegmentedControl<int>(
      value: _tabs.index,
      semanticLabel: tr('站源模块'),
      onChanged: (index) {
        FocusManager.instance.primaryFocus?.unfocus();
        _tabs.animateTo(index, duration: Motion.of(context, Motion.medium));
      },
      segments: [
        for (final (index, tab) in _visibleTabs.indexed)
          CineSegment(value: index, label: tab.label),
      ],
    ),
    body: (context, top, bottom, inset) {
      final padding = EdgeInsets.fromLTRB(inset, top + 8, inset, bottom);
      return CineTabViewport(
        controller: _tabs,
        active: _tabs.index,
        page: (index) => switch (_visibleTabs[index]) {
          _ModulesTab.installed => _installedTab(androidPadding: padding),
          _ModulesTab.online => _catalogTab(
            bundled: false,
            androidPadding: padding,
          ),
          _ModulesTab.bundled => _catalogTab(
            bundled: true,
            androidPadding: padding,
          ),
          _ModulesTab.manual => _androidManualTab(padding),
        },
      );
    },
  );

  Widget _androidManualTab(EdgeInsets padding) {
    final enabled = _canInstall;
    return _list(
      [
        _AndroidModuleAction(
          icon: Icons.folder_open_rounded,
          title: tr('选择本地文件'),
          subtitle: tr('可多选单站源 ZIP，确认后批量安装'),
          onTap: enabled ? _installFile : null,
        ),
        _AndroidModuleAction(
          icon: Icons.archive_outlined,
          title: tr('导入多源 ZIP'),
          subtitle: tr('可多选多源 ZIP，勾选要安装的站源'),
          onTap: enabled ? _installBundle : null,
        ),
        _AndroidModuleAction(
          icon: Icons.link_rounded,
          title: tr('输入下载地址'),
          onTap: enabled ? _installAddress : null,
        ),
        _AndroidModuleAction(
          icon: Icons.qr_code_rounded,
          title: tr('局域网传输安装'),
          subtitle: tr('同一局域网下扫码发送地址或上传 .zip 安装包'),
          onTap: enabled ? _installLan : null,
        ),
      ],
      androidPadding: padding,
      tab: _ModulesTab.manual,
    );
  }

  Widget _androidInstalledToolbar(
    bool sorting,
    bool canSort,
    VoidCallback toggleSort,
  ) => Row(
    spacing: 6,
    children: [
      Expanded(
        child: sorting
            ? CineNotice(message: tr('拖动调整顺序'), icon: Icons.drag_handle_rounded)
            : CineSearchInput(
                controller: _installedSearch,
                hint: tr('搜索已安装站源（支持拼音首字母）'),
                onChanged: (_) => _clearAndroidModuleMatches(),
              ),
      ),
      if (!sorting && _showModuleExport)
        CineRoundAction(
          icon: Icons.ios_share_rounded,
          label: tr('批量导出'),
          onPressed: _canExportModules ? _exportBundle : null,
        ),
      if (canSort)
        CineRoundAction(
          icon: sorting ? Icons.done_rounded : Icons.reorder_rounded,
          label: sorting ? tr('完成') : tr('排序'),
          selected: sorting,
          onPressed: _canInstall && _moving == null ? toggleSort : null,
        ),
    ],
  );

  Iterable<Widget> _androidModuleFilters(
    Map<_InstalledFilter, int> counts,
    List<ModuleIndexEntry> updates,
  ) sync* {
    yield CinePillRibbon(
      label: tr('筛选站源'),
      children: [
        for (final entry in counts.entries)
          CineFilterPill(
            label: entry.key.label(entry.value),
            selected: entry.key == _filter,
            onPressed: () => _selectAndroidModuleFilter(entry.key),
          ),
      ],
    );
    if (updates.isNotEmpty && _store.profile.admin && !_store.locked) {
      final colors = Theme.of(context).colorScheme;
      yield _AndroidModuleAction(
        icon: Icons.system_update_alt_rounded,
        title: tr('全部更新 ({0})', [updates.length]),
        color: colors.primaryContainer,
        foreground: colors.onPrimaryContainer,
        onTap: _canInstall ? () => _installAll(updates, update: true) : null,
      );
    }
  }

  Widget _androidRecoveryBanner(int count) {
    final colors = Theme.of(context).colorScheme;
    return CineGroupedCard(
      color: colors.secondaryContainer,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          CineSectionHeader(title: tr('待恢复站源'), count: count),
          Text(
            tr('重新安装对应站源可恢复追剧、观看记录和下载。'),
            style: AppDesign.of(
              context,
            ).body.copyWith(color: colors.onSecondaryContainer),
          ),
        ],
      ),
    );
  }

  Widget _androidReorderItem(SourceModule module, int index) => Padding(
    key: ValueKey(module.id),
    padding: const EdgeInsets.only(bottom: 6),
    child: CineGroupedCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        spacing: 8,
        children: [
          CineBadge(label: '${index + 1}'),
          Expanded(
            child: Text(
              module.name,
              style: AppDesign.of(context).cardTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ReorderableDragStartListener(
            index: index,
            enabled: _canInstall && _moving == null,
            child: Tooltip(
              message: tr('拖动调整顺序'),
              child: const SizedBox.square(
                dimension: 44,
                child: Icon(Icons.drag_handle_rounded),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _androidModuleGroup(
    SourceSectionKey section,
    List<SourceModule> modules,
    bool collapsed,
    bool canEnable,
    bool canDisable,
    VoidCallback toggle,
  ) {
    final design = AppDesign.of(context);
    final icon = switch (section.kind) {
      SourceSectionKind.pinned => Icons.push_pin_outlined,
      SourceSectionKind.named => Icons.folder_outlined,
      SourceSectionKind.regular => Icons.video_library_outlined,
      SourceSectionKind.restricted => Icons.warning_amber_rounded,
      SourceSectionKind.disabled => Icons.pause_circle_outline_rounded,
    };
    final title = sourceSectionTitle(section);
    return CineGroupedCard(
      key: ValueKey(section),
      color: design.surfaceElevated,
      padding: const EdgeInsets.only(left: 8, right: 4),
      child: Row(
        spacing: 4,
        children: [
          Expanded(
            child: Semantics(
              expanded: !collapsed,
              header: true,
              child: CinePressable(
                expand: true,
                onTap: toggle,
                haptic: CineHaptic.selection,
                semanticLabel: '$title · ${tr('{0} 个', [modules.length])}',
                child: Row(
                  spacing: 6,
                  children: [
                    AnimatedRotation(
                      turns: collapsed ? -.25 : 0,
                      duration: Motion.of(context, Motion.short),
                      child: const Icon(
                        Icons.expand_more_rounded,
                        size: CineIconSize.regular,
                      ),
                    ),
                    Icon(icon, size: CineIconSize.md),
                    Expanded(
                      child: Text(
                        title,
                        style: design.cardTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    CineBadge(label: '${modules.length}'),
                  ],
                ),
              ),
            ),
          ),
          if (canEnable || canDisable)
            CineRoundAction(
              icon: Icons.more_horiz_rounded,
              label: tr('分组操作'),
              onPressed: () =>
                  _androidGroupMenu(title, modules, canEnable, canDisable),
            ),
        ],
      ),
    );
  }

  Future<void> _androidGroupMenu(
    String title,
    List<SourceModule> modules,
    bool canEnable,
    bool canDisable,
  ) async {
    final epoch = _store.profileEpoch;
    final selected = await showGlassBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            CineSectionHeader(title: title, count: modules.length),
            _AndroidModuleAction(
              icon: Icons.check_circle_outline_rounded,
              title: tr('整组启用'),
              onTap: canEnable ? () => Navigator.pop(context, true) : null,
            ),
            _AndroidModuleAction(
              icon: Icons.block_rounded,
              title: tr('整组停用'),
              onTap: canDisable ? () => Navigator.pop(context, false) : null,
            ),
          ],
        ),
      ),
    );
    if (selected != null && mounted && _store.profileEpoch == epoch) {
      await _setEnabled(modules, selected);
    }
  }

  Widget _androidInstalledCard(
    SourceModule module,
    ModuleIndexEntry? update,
    Set<String> pins,
  ) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final enabled = _store.sourceEnabled(module.id);
    final group = _store.sourceGroupOf(module.id);
    final error = module.error;
    final version = module.version.isEmpty
        ? tr('未标注')
        : tr('v{0}', [module.version]);
    final canToggle = _toggleFor(module);
    void open() => _androidModuleMenu(module, update);
    return CineGroupedCard(
      key: ValueKey(module.id),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      child: Row(
        spacing: 2,
        children: [
          Expanded(
            child: CinePressable(
              expand: true,
              onTap: open,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Row(
                    spacing: 4,
                    children: [
                      if (pins.contains(module.id))
                        Icon(
                          Icons.push_pin_rounded,
                          size: 15,
                          color: colors.primary,
                        ),
                      Flexible(
                        child: Text(
                          module.name,
                          style: design.cardTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      CineBadge(label: version),
                      if (enabled) SourceHealthBadge(id: module.id),
                      if (group.isNotEmpty) CineBadge(label: group),
                      if (module.adult)
                        CineBadge(
                          label: tr('限制级'),
                          icon: Icons.warning_amber_rounded,
                        ),
                      if (!enabled) CineBadge(label: tr('已停用')),
                      if (update case final update?)
                        CineBadge(
                          label: tr('可更新到 {0}', [update.version]),
                          tone: CineBadgeTone.update,
                        ),
                    ],
                  ),
                  if (error.isNotEmpty || module.description.isNotEmpty)
                    Text(
                      error.isNotEmpty ? error : module.description,
                      style: design.meta.copyWith(
                        color: error.isNotEmpty
                            ? colors.error
                            : design.textSecondary,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ),
          Tooltip(
            message: tr('切换 {0} 的启停状态', [module.name]),
            child: Switch(
              value: enabled,
              onChanged: canToggle,
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
          CineRoundAction(
            icon: Icons.more_vert_rounded,
            label: tr('更多操作'),
            onPressed: open,
          ),
        ],
      ),
    );
  }

  Future<void> _androidModuleMenu(
    SourceModule module,
    ModuleIndexEntry? update,
  ) async {
    final run = await showGlassBottomSheet<VoidCallback>(
      context: context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
      builder: (context) => ListenableBuilder(
        listenable: Listenable.merge([
          _store.sessionListenable,
          _store.sourceListenable,
        ]),
        builder: (context, _) {
          final enabled = _store.sourceEnabled(module.id);
          final toggle = _toggleFor(module);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                CineSectionHeader(title: module.name),
                if (module.error.isNotEmpty)
                  CineNotice(message: module.error, warning: true),
                if (update case final update?)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: CineBadge(
                      label: tr('可更新到 {0}', [update.version]),
                      tone: CineBadgeTone.update,
                    ),
                  ),
                if (toggle != null)
                  _AndroidModuleAction(
                    icon: enabled
                        ? Icons.block_rounded
                        : Icons.check_circle_outline_rounded,
                    title: enabled ? tr('禁用') : tr('启用'),
                    onTap: () => Navigator.pop<VoidCallback>(
                      context,
                      () => toggle(!enabled),
                    ),
                  ),
                for (final command in _commands(module, update, details: true))
                  _AndroidModuleAction(
                    icon: command.icon,
                    title: command.label,
                    onTap: () => Navigator.pop(context, command.run),
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted) run?.call();
  }
}

Widget _moduleNotice(
  String message, {
  required bool android,
  bool warning = false,
}) => android ? CineNotice(message: message, warning: warning) : _Note(message);

Widget _cineModuleClose(BuildContext context) =>
    CineFilterPill(label: tr('关闭'), onPressed: () => Navigator.pop(context));

class _AndroidModuleAction extends StatelessWidget {
  const _AndroidModuleAction({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.color,
    this.foreground,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Color? color;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final ink = onTap == null
        ? design.textSecondary
        : foreground ?? design.textPrimary;
    return CinePressable(
      expand: true,
      semanticLabel: [title, ?subtitle].join(tr('，')),
      borderRadius: BorderRadius.circular(CineRadius.radiusMD),
      onTap: onTap,
      child: CineGroupedCard(
        color: color,
        padding: const EdgeInsets.all(10),
        child: Row(
          spacing: 8,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                icon,
                size: CineIconSize.md,
                color: colors.onSecondaryContainer,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Text(title, style: design.cardTitle.copyWith(color: ink)),
                  if (subtitle case final description?)
                    Text(
                      description,
                      style: design.meta.copyWith(
                        color: foreground ?? design.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            if (onTap != null)
              Icon(
                Icons.chevron_right_rounded,
                size: CineIconSize.md,
                color: ink,
              ),
          ],
        ),
      ),
    );
  }
}

class _AndroidModuleIndexCard extends StatelessWidget {
  const _AndroidModuleIndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
  });
  final ModuleIndexEntry entry;
  final String? records;
  final VoidCallback? onInstall;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return CineGroupedCard(
      borderColor: records == null
          ? null
          : colors.primary.withValues(alpha: .5),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(child: Text(entry.name, style: design.sectionTitle)),
              CineRoundAction(
                icon: Icons.download_rounded,
                label: tr('安装'),
                onPressed: onInstall,
              ),
            ],
          ),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              CineBadge(
                label: tr('版本：{0}', [
                  entry.version.isEmpty ? tr('未标注') : entry.version,
                ]),
              ),
              CineBadge(
                label: tr('标识：{0}', [entry.id]),
                tone: CineBadgeTone.source,
              ),
              if (entry.repositoryLabel.isNotEmpty)
                CineBadge(
                  label: entry.repositoryLabel,
                  tone: CineBadgeTone.source,
                ),
              if (entry.adult)
                CineBadge(label: tr('限制级'), icon: Icons.warning_amber_rounded),
            ],
          ),
          if (entry.description.isNotEmpty)
            Text(entry.description, style: design.body),
          if (records case final records?)
            Text(
              tr('待恢复：{0}', [records]),
              style: design.meta.copyWith(color: colors.primary),
            ),
        ],
      ),
    );
  }
}

Widget _androidModuleFacts(
  BuildContext context,
  SourceModule module,
  List<(String, String, int, bool, bool)> facts,
) {
  final design = AppDesign.of(context);
  final colors = Theme.of(context).colorScheme;
  return SingleChildScrollView(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (module.description.isNotEmpty)
          Text(module.description, style: design.body),
        for (final (title, body, _, warning, _) in facts)
          CineGroupedCard(
            padding: const EdgeInsets.all(10),
            color: warning ? colors.errorContainer : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  title,
                  style: design.cardTitle.copyWith(
                    color: warning
                        ? colors.onErrorContainer
                        : design.textPrimary,
                  ),
                ),
                SelectableText(
                  body,
                  style: design.meta.copyWith(
                    color: warning
                        ? colors.onErrorContainer
                        : design.textSecondary,
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}
