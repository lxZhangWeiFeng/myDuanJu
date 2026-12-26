import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../lan_module_server.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_updates.dart';
import '../../source_account.dart';
import '../../source_modules.dart';
import '../../source_organization.dart';
import '../android/components/cine_browse.dart';
import '../android/components/cine_cards.dart';
import '../android/components/cine_collection.dart';
import '../android/components/cine_pressable.dart';
import '../android/components/glass_surface.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../settings/settings_rows.dart';
import '../settings/source_account_view.dart';
import '../shell/app_shell.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/search_field.dart';
import '../widgets/source_health_badge.dart';
import 'installed_module_widgets.dart';
import 'lan_transfer_dialog.dart';
import 'module_bundle_install.dart';
import 'module_install.dart';
import 'module_repository_dialog.dart';
import 'module_uninstall.dart';

part '../android/pages/android_modules_page.dart';
part 'python_dependency_install.dart';
part 'python_module_install.dart';
part 'python_sandbox_page.dart';

class ModulesPage extends StatefulWidget {
  const ModulesPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ModulesPage> createState() => _ModulesPageState();
}

Map<String, String> _missingSources(
  LocalStore store,
  AppRepository repository,
) {
  final records = store.missingSourceRecords();
  final downloads = repository.missingSourceDownloads();
  final sources = {
    ...records.follows.keys,
    ...records.history.keys,
    ...downloads.keys,
  }.toList()..sort();
  String describe(String source) => [
    if (records.follows[source] case final count?) tr('追剧 {0} 部', [count]),
    if (records.history[source] case final count?) tr('观看记录 {0} 条', [count]),
    if (downloads[source] case final count?) tr('下载 {0} 集', [count]),
  ].join(tr('，'));
  return {for (final source in sources) source: describe(source)};
}

List<SourceModule> _arranged(List<SourceModule> modules, List<String> order) {
  final byId = {for (final module in modules) module.id: module};
  return [for (final id in order) ?byId.remove(id), ...byId.values];
}

enum _ModulesTab {
  installed,
  online,
  bundled,
  manual;

  String get label => switch (this) {
    installed => tr('已安装'),
    online => tr('在线仓库'),
    bundled => tr('内置'),
    manual => tr('手动'),
  };
}

List<_ModulesTab> get _visibleTabs => [
  _ModulesTab.installed,
  _ModulesTab.online,
  _ModulesTab.bundled,
  _ModulesTab.manual,
];

List<String> get _tabLabels => [for (final tab in _visibleTabs) tab.label];

enum _InstalledFilter {
  all,
  updates,
  enabled,
  disabled,
  errors;

  bool matches(SourceModule module, bool enabled, bool hasUpdate) =>
      switch (this) {
        all => true,
        updates => hasUpdate,
        _InstalledFilter.enabled => enabled,
        disabled => !enabled,
        errors => module.error.isNotEmpty,
      };

  String label(int count) => switch (this) {
    all => tr('全部 ({0})', [count]),
    updates => tr('有更新 ({0})', [count]),
    enabled => tr('已启用 ({0})', [count]),
    disabled => tr('已停用 ({0})', [count]),
    errors => tr('异常 ({0})', [count]),
  };
}

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: _tabLabels.length, vsync: this)
    ..addListener(_tabChanged);
  List<SourceModule>? _modules;
  List<String>? _moving;
  int? _sortEpoch;
  final _installedSearch = TextEditingController();
  final _repositorySearch = TextEditingController();
  final _repositoryFilter = ValueNotifier('');
  _InstalledFilter _filter = _InstalledFilter.all;
  final _collapsedSections = <SourceSectionKey, bool>{};
  final _collapsedMatches = <SourceSectionKey, bool>{};
  String? _error;
  ModuleStore? _index;
  String? _indexError;
  int _indexRequest = 0;
  bool _indexLoading = false;
  bool _managingRepositories = false;
  bool _busy = false;

  var _revision = 0;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'modules-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'modules-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in _tabLabels) FocusNode()];
  var _detailFocused = false;

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _canInstall => _store.profile.admin && !_store.locked && !_busy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refresh();
      _loadIndex();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    _installedSearch.dispose();
    _repositorySearch.dispose();
    _repositoryFilter.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) setState(() {});
  }

  void _clearAndroidModuleMatches() => setState(_collapsedMatches.clear);

  void _selectAndroidModuleFilter(_InstalledFilter filter) => setState(() {
    _filter = filter;
    _collapsedMatches.clear();
  });

  Future<void> _refresh() async {
    try {
      final modules = await _repository.modules();
      if (mounted) {
        setState(() {
          _modules = modules;
          _error = null;
          _revision++;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => _error = '$failure');
    }
  }

  Future<void> _loadIndex({bool force = false}) async {
    final request = ++_indexRequest;
    final epoch = _store.profileEpoch;
    setState(() {
      _indexLoading = true;
      _indexError = null;
    });
    bool current() =>
        mounted && request == _indexRequest && epoch == _store.profileEpoch;
    try {
      final index = await _repository.moduleIndex(force: force);
      if (!current()) return;
      if (!index.repositories.any(
        (repo) => repo.id == _repositoryFilter.value && repo.active,
      )) {
        _repositoryFilter.value = '';
      }
      setState(() => _index = index);
    } catch (failure) {
      if (current()) setState(() => _indexError = '$failure');
    } finally {
      if (mounted && request == _indexRequest) {
        setState(() => _indexLoading = false);
      }
    }
  }

  Future<void> _manageRepositories() async {
    if (!_canInstall || _managingRepositories) return;
    _managingRepositories = true;
    final epoch = _store.profileEpoch;
    try {
      final changed = await showModuleRepositoryManager(
        context,
        _repository,
        _index?.repositories ?? const [],
      );
      if (changed && mounted && epoch == _store.profileEpoch) {
        await _loadIndex();
      }
    } finally {
      _managingRepositories = false;
    }
  }

  void _show(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _openPythonSandbox() => _run(() {
    final repository = _repository;
    final store = _store;
    return openPage<void>(
      context,
      (_) => _PythonSandboxPage(repository: repository, store: store),
    );
  });

  Future<void> _run(Future<void> Function() work) async {
    if (!mounted || !_canInstall) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      _show('$failure');
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<void> _installIndexed(ModuleIndexEntry entry) => _run(() async {
    final epoch = _store.profileEpoch;
    bool canContinue() => mounted && _canManageModules(_store, epoch);
    final repository = _repository;
    if (entry.isPython &&
        !await configurePythonModuleRuntime(
          context,
          repository,
          canContinue: canContinue,
        )) {
      return;
    }
    if (!canContinue()) return;
    final module = await repository.prepareModule(
      indexed: entry.id,
      repositoryId: entry.repositoryId,
      repositoryUrl: entry.bundled ? '' : entry.repositoryUrl,
      version: entry.bundled ? '' : entry.version,
      bundled: entry.bundled,
    );
    try {
      if (canContinue()) await _install(module, entry: entry);
    } finally {
      try {
        await repository.discardModulePackages([module.token]);
      } catch (_) {}
    }
  });

  Future<void> _install(SourceModule module, {ModuleIndexEntry? entry}) async {
    if (!mounted) return;
    final message = await _installPreparedModule(
      context,
      _repository,
      _store,
      module,
      entry: entry,
    );
    if (message != null) _show(message);
  }

  Future<void> _installAll(
    List<ModuleIndexEntry> entries, {
    bool update = false,
  }) async {
    if (!_canInstall || entries.isEmpty) return;
    final epoch = _store.profileEpoch;
    final accepted = await showDialog<bool>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => BatchInstallDialog(
        entries: entries,
        update: update,
        title: update
            ? tr('更新 {0} 个站源？', [entries.length])
            : tr('安装 {0} 个站源？', [entries.length]),
        message: update ? tr('这些站源会逐个更新，保留原有启停状态。') : tr('这些站源会逐个安装并启用。'),
      ),
    );
    if (accepted != true || !mounted || _store.profileEpoch != epoch) return;
    await _run(
      () async => _show(
        (await installIndexedModules(
          context,
          _repository,
          _store,
          entries,
          enable: !update,
          verb: update ? tr('更新') : null,
          canContinue: () =>
              mounted &&
              _store.profile.admin &&
              !_store.locked &&
              _store.profileEpoch == epoch,
        )).message,
      ),
    );
  }

  Future<void> _installFile() => _run(() async {
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
    } on PlatformException catch (error) {
      if (error.code == 'explorer_not_found') {
        throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
      }
      rethrow;
    }
    if (file == null) return;
    var location = file.path;
    if (location == null) {
      final size = await file.length();
      if (size == null || size > 8 * 1024 * 1024) {
        throw AppFailure(tr('安装包过大或无法读取'));
      }
      location = path.join(
        (await getApplicationCacheDirectory()).path,
        'module-picked.zip',
      );
      await File(location).writeAsBytes(await file.readAsBytes());
    }
    await _install(await _repository.prepareModule(file: location));
  });

  Future<void> _installBundle() => _run(
    () => installLocalModuleBundle(
      context,
      _repository,
      _store,
      onDetails: _details,
    ),
  );

  Future<void> _installAddress() async {
    final address = await showDialog<String>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => const _AddressDialog(),
    );
    if (address == null || address.isEmpty) return;
    await _run(
      () async => _install(await _repository.prepareModule(url: address)),
    );
  }

  Future<void> _installLan() async {
    final payload = await showLanTransferDialog(context);
    if (payload == null || !mounted) return;
    await _run(() async {
      switch (payload) {
        case LanModuleUrl(:final url):
          await _install(await _repository.prepareModule(url: url));
        case LanModuleFile(:final path):
          try {
            await _install(await _repository.prepareModule(file: path));
          } finally {
            try {
              await File(path).delete();
            } catch (_) {}
          }
      }
    });
  }

  Future<void> _uninstall(SourceModule module) async {
    if (await confirmUninstallSource(context, name: module.name)) {
      await _remove(module);
    }
  }

  Future<void> _remove(SourceModule module) => _run(() async {
    await uninstallSingleSourceModule(_repository, module.id);
    _show(tr('{0} 已卸载', [module.name]));
  });

  bool _canToggle(SourceModule module) =>
      module.error.isEmpty && SourceSite.isAvailable(module.id);

  Future<void> _setEnabled(Iterable<SourceModule> modules, bool enabled) async {
    if (!_canInstall) return;
    final ids = {
      for (final module in modules)
        if (_canToggle(module) && _store.sourceEnabled(module.id) != enabled)
          module.id,
    };
    if (ids.isEmpty) return;
    final repository = _repository;
    final epoch = _store.profileEpoch;
    await saveSetting(context, () async {
      await _store.setSourcesEnabledBatch(ids, enabled);
      if (enabled) {
        for (final id in ids) {
          if (!mounted || !_canManageModules(_store, epoch)) return;
          final warning = await initializeEnabledModule(repository, _store, id);
          if (warning != null && mounted && _canManageModules(_store, epoch)) {
            _show(warning);
          }
        }
      } else if (repository.supportsDownloads) {
        await Future.wait([
          for (final id in ids)
            repository.controlDownloads('pauseSource', id: id),
        ]);
      }
    });
  }

  ValueChanged<bool>? _toggleFor(SourceModule module) =>
      _canInstall && _canToggle(module)
      ? (value) => _setEnabled([module], value)
      : null;

  Future<void> _togglePin(SourceModule module) async {
    if (!_canInstall) return;
    await saveSetting(
      context,
      () =>
          _store.setSourcePinned(module.id, !_store.isSourcePinned(module.id)),
    );
  }

  Future<void> _setGroup(SourceModule module) async {
    if (!_canInstall) return;
    final epoch = _store.profileEpoch;
    final group = await showDialog<String>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => SourceGroupDialog(
        group: _store.sourceGroupOf(module.id),
        groups: _store.customSourceGroupNames,
      ),
    );
    if (group == null ||
        !mounted ||
        !_canInstall ||
        _store.profileEpoch != epoch) {
      return;
    }
    await saveSetting(context, () => _store.setSourceGroup(module.id, group));
  }

  Widget _accountButton(SourceModule module) => SourceAccountButton(
    source: module.id,
    sourceName: module.name,
    admin: _canInstall,
    revision: _revision,
  );

  Future<void> _account(SourceModule module) async {
    if (!_canInstall) return;
    await showDialog<void>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (dialog) => ListenableBuilder(
        listenable: Listenable.merge([
          _store.sessionListenable,
          _store.sourceListenable,
        ]),
        builder: (context, _) => isAndroidUi(context)
            ? CineDialogPanel(
                title: tr('账号管理'),
                body: Text(module.name, style: AndroidDesign.of(context).body),
                actions: [_accountButton(module), _cineModuleClose(dialog)],
              )
            : AlertDialog(
                title: Text(tr('账号管理')),
                content: Text(module.name),
                actions: [_accountButton(module), _closeModuleDialog(dialog)],
              ),
      ),
    );
  }

  List<ModuleCardAction> _commands(
    SourceModule module,
    ModuleIndexEntry? update, {
    bool details = false,
  }) {
    final pinned = _store.isSourcePinned(module.id);
    final manage = _canInstall;
    return [
      if (manage) ...[
        (
          label: pinned ? tr('取消置顶') : tr('置顶站源'),
          icon: pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
          run: () => _togglePin(module),
        ),
        (
          label: tr('设置分组'),
          icon: Icons.folder_outlined,
          run: () => _setGroup(module),
        ),
        if (details && sourceAccountAvailable(module.id))
          (
            label: tr('账号管理'),
            icon: Icons.manage_accounts_outlined,
            run: () => _account(module),
          ),
      ],
      if (details)
        (
          label: tr('模块详情'),
          icon: Icons.info_outline_rounded,
          run: () =>
              isAndroidUi(context) ? _details(module) : _menu(module, update),
        ),
      if (manage && update != null)
        (
          label: tr('更新模块'),
          icon: Icons.cloud_upload_outlined,
          run: () => _installIndexed(update),
        ),
      if (manage)
        (
          label: tr('卸载模块'),
          icon: Icons.delete_outline_rounded,
          run: () => _uninstall(module),
        ),
    ];
  }

  Future<void> _details(SourceModule module) => showDialog<void>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (_) => _ModuleDialog(module: module, install: false),
  );

  Future<void> _menu(SourceModule module, ModuleIndexEntry? update) =>
      showDialog<void>(
        context: context,
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([
            _store.sessionListenable,
            _store.sourceListenable,
          ]),
          builder: (_, _) => _ModuleMenu(
            module: module,
            update: update,
            enabled: _store.sourceEnabled(module.id),
            onToggle: _toggleFor(module),
            actions: _commands(module, update),
            account: sourceAccountAvailable(module.id)
                ? _accountButton(module)
                : null,
          ),
        ),
      );

  EdgeInsets get _listPadding => AppScope.of(context).television
      ? const EdgeInsets.fromLTRB(24, 8, televisionInset, 27)
      : const EdgeInsets.fromLTRB(16, 8, 16, 24);

  Widget _list(
    List<Widget> children, {
    double spacing = 12,
    EdgeInsets? androidPadding,
    _ModulesTab? tab,
  }) => ListView.separated(
    key: androidPadding == null
        ? null
        : PageStorageKey(('android-modules', tab)),
    primary: androidPadding == null ? null : false,
    keyboardDismissBehavior: androidPadding == null
        ? null
        : ScrollViewKeyboardDismissBehavior.onDrag,
    padding: androidPadding ?? _listPadding,
    itemCount: children.length,
    itemBuilder: (_, index) => children[index],
    separatorBuilder: (_, _) => SizedBox(height: spacing),
  );

  Future<void> _reorder(List<SourceModule> modules, int from, int to) async {
    if (!_canInstall || _moving != null || from == to) return;
    final ids = [for (final module in modules) module.id];
    ids.insert(to, ids.removeAt(from));
    setState(() => _moving = ids);
    await saveSetting(context, () => _store.setSourceOrder(ids));
    if (mounted) setState(() => _moving = null);
  }

  Widget _reorderable(
    List<SourceModule> modules, {
    EdgeInsets? androidPadding,
  }) => ReorderableListView.builder(
    key: androidPadding == null
        ? null
        : const PageStorageKey('android-module-order'),
    primary: androidPadding == null ? null : false,
    padding: androidPadding ?? _listPadding,
    buildDefaultDragHandles: false,
    itemCount: modules.length,
    onReorderItem: (from, to) => _reorder(modules, from, to),
    itemBuilder: (context, index) {
      final module = modules[index];
      if (androidPadding != null) return _androidReorderItem(module, index);
      return Padding(
        key: ValueKey(module.id),
        padding: const EdgeInsets.only(bottom: 6),
        child: GroupCard(
          children: [
            ListTile(
              title: Text(
                module.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: ReorderableDragStartListener(
                index: index,
                enabled: _canInstall && _moving == null,
                child: Tooltip(
                  message: tr('拖动调整顺序'),
                  child: const SizedBox.square(
                    dimension: 48,
                    child: Icon(Icons.drag_handle_rounded),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Map<String, ModuleIndexEntry> _updates(List<SourceModule> modules) => {
    for (final update in availableModuleUpdates(
      modules,
      _index?.updateEntries ?? const [],
      const {},
    ))
      update.module.id: update.latest,
  };

  Widget _filterBar(
    Map<_InstalledFilter, int> counts,
    List<ModuleIndexEntry> updates,
  ) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          for (final (filter, count) in counts.entries.map(
            (entry) => (entry.key, entry.value),
          )) ...[
            if (filter != _InstalledFilter.errors ||
                count > 0 ||
                filter == _filter)
              FocusRing(
                radius: 8,
                child: ChoiceChip(
                  label: Text(filter.label(count)),
                  selected: _filter == filter,
                  backgroundColor:
                      filter == _InstalledFilter.updates && count > 0
                      ? colors.tertiaryContainer
                      : null,
                  labelStyle:
                      filter == _InstalledFilter.updates &&
                          count > 0 &&
                          _filter != filter
                      ? TextStyle(color: colors.onTertiaryContainer)
                      : null,
                  onSelected: (_) => setState(() {
                    _filter = filter;
                    _collapsedMatches.clear();
                  }),
                ),
              ),
            if (filter == _InstalledFilter.updates &&
                updates.isNotEmpty &&
                !_store.locked &&
                _store.profile.admin)
              FocusRing(
                radius: 20,
                child: TextButton.icon(
                  icon: const Icon(Icons.system_update_alt_rounded),
                  label: Text(tr('全部更新 ({0})', [updates.length])),
                  onPressed: _canInstall
                      ? () => _installAll(updates, update: true)
                      : null,
                ),
              ),
          ],
        ],
      ),
    );
  }

  bool _collapsed(
    SourceSectionKey section,
    bool filtering, {
    bool android = false,
  }) => filtering
      ? _collapsedMatches[section] ?? false
      : _collapsedSections[section] ??
            (section.kind == SourceSectionKind.disabled ||
                section.kind == SourceSectionKind.restricted &&
                    (_store.blurCoversLaunch != 'off' ||
                        _store.incognitoBrowse != 'off' ||
                        android && _hasAndroidCoverBlur));

  bool get _hasAndroidCoverBlur => switch (CoverBlurScope.of(context)) {
    CoverBlurScope(enabled: true, mode: CoverBlur.adult || CoverBlur.all) =>
      true,
    _ => false,
  };

  Widget _sectionHeader(
    SourceSectionKey section,
    List<SourceModule> modules,
    bool filtering, {
    bool android = false,
  }) {
    final collapsed = _collapsed(section, filtering, android: android);
    final switchable = _canInstall
        ? modules.where(_canToggle)
        : const <SourceModule>[];
    void toggle() => setState(
      () => (filtering ? _collapsedMatches : _collapsedSections)[section] =
          !collapsed,
    );
    final canEnable = switchable.any(
      (module) => !_store.sourceEnabled(module.id),
    );
    final canDisable = switchable.any(
      (module) => _store.sourceEnabled(module.id),
    );
    return android
        ? _androidModuleGroup(
            section,
            modules,
            collapsed,
            canEnable,
            canDisable,
            toggle,
          )
        : InstalledModuleSectionHeader(
            key: ValueKey(section),
            section: section,
            count: modules.length,
            collapsed: collapsed,
            onToggle: toggle,
            canEnable: canEnable,
            canDisable: canDisable,
            onSetEnabled: (enabled) => _setEnabled(modules, enabled),
          );
  }

  Widget _installedCard(
    SourceModule module,
    ModuleIndexEntry? update,
    Set<String> pins,
  ) => InstalledModuleCard(
    key: ValueKey(module.id),
    module: module,
    update: update,
    pinned: pins.contains(module.id),
    group: _store.sourceGroupOf(module.id),
    enabled: _store.sourceEnabled(module.id),
    onToggle: _toggleFor(module),
    onDetails: () => _menu(module, update),
    actions: _commands(module, update, details: true),
  );

  Widget _installedTab({EdgeInsets? androidPadding}) {
    final android = androidPadding != null;
    final loaded = _modules;
    final error = _error;
    if (loaded == null || loaded.isEmpty) {
      return _list(
        [
          if (error != null)
            _moduleNotice(error, android: android, warning: true)
          else if (loaded == null)
            const _Loading()
          else
            _moduleNotice(
              tr('还没有安装模块。站源以模块的形式提供，可以从在线仓库、内置或手动安装。'),
              android: android,
            ),
        ],
        androidPadding: androidPadding,
        tab: _ModulesTab.installed,
      );
    }
    final modules = _arranged(
      loaded,
      _moving ??
          {
            ..._store.sourceOrder,
            for (final site in SourceSite.allValues) site.id,
          }.toList(),
    );
    final canSort =
        modules.length > 1 &&
        _store.profile.admin &&
        !_store.locked &&
        !AppScope.of(context).television;
    final sorting = canSort && _sortEpoch == _store.profileEpoch;
    void toggleSort() {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _sortEpoch = sorting ? null : _store.profileEpoch);
    }

    final toolbar = android
        ? _androidInstalledToolbar(sorting, canSort, toggleSort)
        : Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              spacing: 8,
              children: [
                Expanded(
                  child: sorting
                      ? Text(tr('拖动调整顺序'))
                      : SearchField(
                          controller: _installedSearch,
                          hint: tr('搜索已安装站源（支持拼音首字母）'),
                          onSubmitted: (_) {},
                          onChanged: (_) => setState(_collapsedMatches.clear),
                        ),
                ),
                if (canSort)
                  FocusRing(
                    radius: 20,
                    child: TextButton.icon(
                      icon: Icon(
                        sorting ? Icons.check_rounded : Icons.reorder_rounded,
                      ),
                      label: Text(sorting ? tr('完成') : tr('排序')),
                      onPressed: _canInstall && _moving == null
                          ? toggleSort
                          : null,
                    ),
                  ),
              ],
            ),
          );
    if (sorting) {
      return Column(
        children: [
          Padding(
            padding: (androidPadding ?? _listPadding).copyWith(bottom: 0),
            child: toolbar,
          ),
          Expanded(
            child: _reorderable(
              modules,
              androidPadding: androidPadding?.copyWith(top: 0),
            ),
          ),
        ],
      );
    }

    final updates = _updates(modules);
    final pins = _store.pinnedSources;
    final query = _installedSearch.text.trim();
    final filtering = query.isNotEmpty || _filter != _InstalledFilter.all;
    final matches = modules
        .where(
          (module) => matchesModuleQuery(
            module,
            query,
            customGroup: _store.sourceGroupOf(module.id),
          ),
        )
        .toList();
    bool matchesFilter(SourceModule module, _InstalledFilter filter) =>
        filter.matches(
          module,
          _store.sourceEnabled(module.id),
          updates.containsKey(module.id),
        );
    final sections = groupSourceItems(
      matches.where((module) => matchesFilter(module, _filter)),
      idOf: (module) => module.id,
      isAdult: (module) => module.adult,
      pinned: pins,
      customGroupOf: _store.sourceGroupOf,
      isEnabled: _store.sourceEnabled,
      builtInGroupOf: (id) => SourceSite.byId(id).groupLabel,
    );
    final counts = {
      for (final filter in _InstalledFilter.values)
        filter: matches.where((module) => matchesFilter(module, filter)).length,
    };
    final latest = updates.values.toList();
    return _list(
      [
        toolbar,
        if (android)
          ..._androidModuleFilters(counts, latest)
        else
          _filterBar(counts, latest),
        if (error != null)
          _moduleNotice(error, android: android, warning: true),
        if (sections.isEmpty) _moduleNotice(tr('没有匹配的站源'), android: android),
        for (final section in sections.entries) ...[
          _sectionHeader(
            section.key,
            section.value,
            filtering,
            android: android,
          ),
          if (!_collapsed(section.key, filtering, android: android))
            for (final module in section.value)
              if (android)
                _androidInstalledCard(module, updates[module.id], pins)
              else
                _installedCard(module, updates[module.id], pins),
        ],
      ],
      spacing: 6,
      androidPadding: androidPadding,
      tab: _ModulesTab.installed,
    );
  }

  Widget _repositoryPills(
    List<ModuleRepository> repositories, {
    required bool android,
    required int total,
  }) {
    final choices = [
      ('', tr('全部 ({0})', [total])),
      for (final repo in repositories) (repo.id, repo.label),
    ];
    final selected = _repositoryFilter.value;
    if (android) {
      return CinePillRibbon(
        label: tr('订阅源'),
        children: [
          for (final (id, label) in choices)
            CineFilterPill(
              label: label,
              selected: selected == id,
              onPressed: () => _repositoryFilter.value = id,
            ),
          CineFilterPill(
            label: '+ ${tr('管理订阅源')}',
            onPressed: _canInstall ? _manageRepositories : null,
          ),
        ],
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          for (final (id, label) in choices)
            FocusRing(
              radius: 12,
              child: ChoiceChip(
                label: Text(label),
                selected: selected == id,
                onSelected: (_) => _repositoryFilter.value = id,
              ),
            ),
          FocusRing(
            radius: 12,
            child: ActionChip(
              avatar: const Icon(Icons.add_rounded),
              label: Text(tr('管理订阅源')),
              onPressed: _canInstall ? _manageRepositories : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _repositoryEmptyState({
    required bool android,
    required bool configured,
  }) {
    final message = configured
        ? tr('已配置的订阅源均已停用，请在管理订阅源中启用。')
        : tr('还没有配置在线订阅源，请先手动添加订阅源。');
    final label = tr('管理订阅源');
    final manage = _canInstall ? _manageRepositories : null;
    const padding = EdgeInsets.all(CineSpace.spaceMD);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CineSpace.spaceSM,
      children: [
        Text(message, style: android ? AndroidDesign.of(context).body : null),
        if (android)
          CineActionPill(
            label: label,
            icon: Icons.rss_feed_rounded,
            onPressed: manage,
          )
        else
          FocusRing(
            radius: 20,
            child: FilledButton.icon(
              icon: const Icon(Icons.rss_feed_rounded),
              label: Text(label),
              onPressed: manage,
            ),
          ),
      ],
    );
    return android
        ? CineGroupedCard(padding: padding, child: body)
        : GroupCard(
            children: [Padding(padding: padding, child: body)],
          );
  }

  Widget _catalogTab({required bool bundled, EdgeInsets? androidPadding}) {
    if (bundled) {
      return _catalogList(bundled: true, androidPadding: androidPadding);
    }
    return ListenableBuilder(
      listenable: Listenable.merge([_repositoryFilter, _repositorySearch]),
      builder: (_, _) =>
          _catalogList(bundled: false, androidPadding: androidPadding),
    );
  }

  Widget _catalogList({required bool bundled, EdgeInsets? androidPadding}) {
    final android = androidPadding != null;
    final enabled = _canInstall;
    final installed = {for (final module in _modules ?? const []) module.id};
    final missing = _missingSources(_store, _repository);
    final selected = bundled ? '' : _repositoryFilter.value;
    final index = _index;
    final repositories = bundled
        ? const <ModuleRepository>[]
        : index?.repositories ?? const <ModuleRepository>[];
    final activeRepositories = [
      for (final repo in repositories)
        if (repo.active) repo,
    ];
    final listed = [
      if (bundled || activeRepositories.isNotEmpty)
        for (final entry
            in (selected.isEmpty ? index?.entries : index?.allEntries) ??
                const <ModuleIndexEntry>[])
          if (entry.bundled == bundled &&
              (selected.isEmpty || entry.repositoryId == selected))
            entry,
    ];
    final entries = <ModuleIndexEntry>[];
    final ordinary = <ModuleIndexEntry>[];
    for (final entry in listed) {
      if (!installed.contains(entry.id)) {
        (missing.containsKey(entry.id) ? entries : ordinary).add(entry);
      }
    }
    entries.addAll(ordinary);
    final searchable =
        activeRepositories.isNotEmpty &&
        (entries.length > 6 || _repositorySearch.text.isNotEmpty);
    final query = searchable ? _repositorySearch.text.trim() : '';
    final shown = query.isEmpty
        ? entries
        : entries
              .where((entry) => matchesModuleIndexQuery(entry, query))
              .toList();
    final recovery = android
        ? shown.where((entry) => missing.containsKey(entry.id)).length
        : 0;
    final failed = activeRepositories
        .where(
          (repo) =>
              repo.lastError.isNotEmpty &&
              (selected.isEmpty || repo.id == selected),
        )
        .toList();
    final installable = Platform.isIOS
        ? entries.where((entry) => !entry.isPython).toList()
        : entries;
    final header = [
      if (activeRepositories.isNotEmpty)
        _repositoryPills(
          activeRepositories,
          android: android,
          total: index?.entries.where((entry) => !entry.bundled).length ?? 0,
        ),
      if (searchable && android)
        CineSearchInput(
          controller: _repositorySearch,
          hint: tr('搜索在线站源（支持拼音）'),
          onChanged: (_) {},
        )
      else if (searchable)
        SearchField(
          controller: _repositorySearch,
          hint: tr('搜索在线站源（支持拼音）'),
          onSubmitted: (_) {},
        ),
      if (_indexLoading && index != null && !bundled)
        const LinearProgressIndicator(),
      if (failed.isNotEmpty)
        _moduleNotice(
          tr('{0} 个订阅源同步失败，请在管理订阅源中查看。', [failed.length]),
          android: android,
          warning: true,
        ),
      if (recovery > 0) _androidRecoveryBanner(recovery),
      if (!bundled && installable.isNotEmpty && query.isEmpty && android)
        _AndroidModuleAction(
          icon: Icons.download_rounded,
          title: tr('安装全部站源'),
          subtitle: tr('在线仓库里还有 {0} 个未安装', [installable.length]),
          onTap: enabled ? () => _installAll(installable) : null,
        )
      else if (!bundled && installable.isNotEmpty && query.isEmpty)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.download_rounded,
              title: tr('安装全部站源'),
              subtitle: tr('在线仓库里还有 {0} 个未安装', [installable.length]),
              enabled: enabled,
              onTap: enabled ? () => _installAll(installable) : null,
            ),
          ],
        ),
      if (_indexError ?? _error case final error?)
        _moduleNotice(error, android: android, warning: true)
      else if (index == null || _modules == null)
        const _Loading()
      else if (!bundled && activeRepositories.isEmpty)
        _repositoryEmptyState(
          android: android,
          configured: repositories.isNotEmpty,
        )
      else if (listed.isEmpty && failed.isEmpty)
        _moduleNotice(
          bundled ? tr('这个安装包没有内置模块。') : tr('仓库里还没有模块。'),
          android: android,
        )
      else if (entries.isEmpty && listed.isNotEmpty)
        _moduleNotice(
          bundled ? tr('内置模块都已安装。') : tr('仓库里的模块都已安装。'),
          android: android,
        )
      else if (searchable && shown.isEmpty && listed.isNotEmpty)
        _moduleNotice(tr('没有匹配的站源'), android: android),
    ];
    final ready = index != null && _modules != null;
    return ListView.separated(
      key: PageStorageKey(('module-catalog', bundled)),
      primary: android ? false : null,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: androidPadding ?? _listPadding,
      itemCount: header.length + (ready ? shown.length : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (_, i) {
        if (i < header.length) return header[i];
        final entry = shown[i - header.length];
        final install = enabled && (!entry.isPython || !Platform.isIOS)
            ? () => _installIndexed(entry)
            : null;
        return android
            ? _AndroidModuleIndexCard(
                entry: entry,
                records: missing[entry.id],
                onInstall: install,
              )
            : _IndexCard(
                entry: entry,
                records: missing[entry.id],
                onInstall: install,
              );
      },
    );
  }

  Widget _manualTab() {
    final enabled = _canInstall;
    return _list([
      GroupCard(
        children: [
          SettingsTile(
            title: tr('选择本地文件'),
            enabled: enabled,
            onTap: enabled ? _installFile : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('导入多源 ZIP'),
            enabled: enabled,
            onTap: enabled ? _installBundle : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            icon: Icons.code_rounded,
            title: tr('PY 沙箱'),
            subtitle: tr('导入 Python 站源，管理运行环境与共享依赖'),
            enabled: enabled,
            onTap: enabled ? _openPythonSandbox : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('输入下载地址'),
            enabled: enabled,
            onTap: enabled ? _installAddress : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('局域网传输安装'),
            subtitle: tr('同一局域网下扫码发送地址或上传 .zip 安装包'),
            enabled: enabled,
            onTap: enabled ? _installLan : null,
          ),
        ],
      ),
    ]);
  }

  List<String> get _healthIds => [
    for (final source in SourceSite.allValues)
      if (!_store.locked &&
          _store.profile.allows(source.id) &&
          _store.sourceEnabled(source.id))
        source.id,
  ];

  _ModulesTab get _activeTab => _visibleTabs[_tabs.index];

  Widget _tabView(_ModulesTab tab) => switch (tab) {
    _ModulesTab.installed => _installedTab(),
    _ModulesTab.online => _catalogTab(bundled: false),
    _ModulesTab.bundled => _catalogTab(bundled: true),
    _ModulesTab.manual => _manualTab(),
  };

  Widget? _refreshButton() => _activeTab == _ModulesTab.online
      ? BarButton(
          icon: Icons.refresh_rounded,
          tooltip: tr('刷新'),
          onPressed: _indexLoading ? null : () => _loadIndex(force: true),
        )
      : null;

  Widget? _repositoriesButton() => _activeTab == _ModulesTab.online
      ? BarButton(
          icon: Icons.rss_feed_rounded,
          tooltip: tr('订阅源'),
          onPressed: _canInstall ? _manageRepositories : null,
        )
      : null;

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      unselectedLabelStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      tabs: [for (final label in _tabLabels) Tab(text: label)],
    ),
  );

  Widget _body() => Column(
    children: [
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [for (final tab in _visibleTabs) _tabView(tab)],
        ),
      ),
    ],
  );

  Widget _content() => _tabView(_activeTab);

  void _select(int index) => _tabs.index = index;

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_tabs.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                tr('模块'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in _tabLabels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == _tabs.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == _tabs.index,
                    onTap: () => _select(index),
                    onFocus: () => _select(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _tabLabels[_tabs.index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (_activeTab == _ModulesTab.installed)
                SourceHealthButton(ids: _healthIds, iconOnly: true),
              ?_repositoriesButton(),
              ?_refreshButton(),
            ],
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      Expanded(
        child: KeyedSubtree(key: ValueKey(_tabs.index), child: _content()),
      ),
    ],
  );

  Widget _television() => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) revealFocus(_groupFocus[_tabs.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      _store.sessionListenable,
      _store.sourceListenable,
      _store.historyListenable,
      _store.followListenable,
    ]),
    builder: (context, _) => isAndroidUi(context)
        ? _androidModules(context)
        : AppScope.of(context).television
        ? _television()
        : Scaffold(
            appBar: AppBar(
              title: Text(tr('模块')),
              actions: [
                if (_activeTab == _ModulesTab.installed)
                  SourceHealthButton(ids: _healthIds, iconOnly: true),
                ?_repositoriesButton(),
                ?_refreshButton(),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: _tabBar(),
              ),
            ),
            body: _body(),
          ),
  );
}

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    required this.entry,
    required this.records,
    required this.onInstall,
  });

  final ModuleIndexEntry entry;
  final String? records;
  final VoidCallback? onInstall;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.35,
    );
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DefaultTextStyle.merge(
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: 18,
                      ),
                      child: _ModuleTitle(entry.name, adult: entry.adult),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      tr('版本：{0}', [
                        entry.version.isEmpty ? tr('未标注') : entry.version,
                      ]),
                      style: meta,
                    ),
                    Text(tr('标识：{0}', [entry.id]), style: meta),
                    if (entry.repositoryLabel.isNotEmpty || entry.isPython)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 5,
                          runSpacing: 4,
                          children: [
                            if (entry.repositoryLabel.isNotEmpty)
                              ModuleBadge(
                                label: entry.repositoryLabel,
                                color: colors.onSecondaryContainer,
                                background: colors.secondaryContainer,
                              ),
                            if (entry.isPython)
                              const ModuleBadge(label: 'Python'),
                          ],
                        ),
                      ),
                    if (entry.isPython && Platform.isIOS)
                      Text(tr('当前环境不支持 Python 站源'), style: meta),
                    if (entry.description.isNotEmpty || records != null)
                      const SizedBox(height: 6),
                    if (entry.description.isNotEmpty) Text(entry.description),
                    if (records case final records?)
                      Text(
                        tr('待恢复：{0}', [records]),
                        style: TextStyle(color: colors.primary),
                      ),
                  ],
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                  ),
                  onPressed: onInstall,
                  icon: const Icon(Icons.download_rounded),
                  label: Text(tr('安装')),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(this.text, {required this.adult});
  final String text;
  final bool adult;

  @override
  Widget build(BuildContext context) {
    if (!adult) return Text(text);
    final colors = Theme.of(context).colorScheme;
    return Row(
      spacing: 8,
      children: [
        Flexible(child: Text(text)),
        ModuleBadge(
          label: tr('限制级'),
          color: colors.onErrorContainer,
          background: colors.errorContainer,
        ),
      ],
    );
  }
}

List<(String, String, int, bool, bool)> _moduleFacts(
  SourceModule module, {
  required bool install,
  ModuleIndexEntry? entry,
}) {
  final version = module.version.isEmpty ? tr('未标注') : module.version;
  final dynamicHosts = module.dynamicHosts;
  return [
    (
      tr('版本'),
      install && module.installed
          ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
          : version,
      1,
      false,
      false,
    ),
    (tr('标识'), module.id, 1, false, false),
    if (module.isPython) (tr('运行时'), 'Python', 1, false, false),
    if (module.pythonCompatibility case final report?)
      (
        tr('依赖预检'),
        _pythonCheckSummary(report),
        4,
        report.hasUnavailable,
        false,
      ),
    if (entry != null && entry.repositoryLabel.isNotEmpty)
      (tr('订阅源'), entry.repositoryLabel, 1, false, false),
    if (entry != null && entry.repositoryUrl.isNotEmpty)
      (tr('订阅源链接'), entry.repositoryUrl, 2, false, true),
    (tr('内容分级'), module.adult ? tr('限制级') : tr('非限制级'), 1, false, false),
    (
      tr('可访问的域名'),
      module.hosts.isEmpty ? tr('无') : module.hosts.join('\n'),
      1,
      false,
      true,
    ),
    if (dynamicHosts != null)
      (
        tr('动态域名'),
        describeDynamicHostPolicy(module),
        3,
        isDynamicHostWarning(module),
        false,
      ),
    if (!install && dynamicHosts != null)
      (
        tr('当前动态域名'),
        dynamicHosts.active.isEmpty
            ? tr('尚未获取')
            : dynamicHosts.active.join('\n'),
        1,
        false,
        true,
      ),
    (
      tr('提供的功能'),
      [
        tr('目录、详情和播放'),
        for (final name in module.capabilities)
          moduleCapabilityNames[name] ?? name,
      ].join(tr('、')),
      2,
      false,
      false,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body, {this.warning = false});
  final String title;
  final String body;
  final bool warning;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(
          body,
          style: warning
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
      ],
    ),
  );
}

class _ModuleDetails extends StatelessWidget {
  const _ModuleDetails({
    required this.module,
    required this.install,
    this.notes = const [],
    this.entry,
  });
  final SourceModule module;
  final bool install;
  final ModuleIndexEntry? entry;
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final label = theme.textTheme.labelLarge;
    final facts = _moduleFacts(module, install: install, entry: entry);
    final content = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: television ? 4 : 0,
        children: [
          ...notes,
          if (module.description.isNotEmpty)
            television
                ? _FoldedText(module.description, maxLines: 3)
                : Text(module.description),
          if (television)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Table(
                columnWidths: const {0: IntrinsicColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  for (final (title, body, lines, warning, list) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: DefaultTextStyle.merge(
                            style: warning
                                ? TextStyle(color: theme.colorScheme.error)
                                : null,
                            child: _FoldedText(
                              body,
                              maxLines: lines,
                              list: list && body.contains('\n'),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _, warning, _) in facts)
              _ModuleFact(title, body, warning: warning),
        ],
      ),
    );
    return television ? SizedBox(width: 600, child: content) : content;
  }
}

class _FoldedText extends StatelessWidget {
  const _FoldedText(this.text, {required this.maxLines, this.list = false});
  final String text;
  final int maxLines;
  final bool list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final items = list ? text.split('\n') : [text];
      final shown = items.first;
      final suffix = items.length > 1 ? ' +${items.length - 1}' : null;
      final painter = TextPainter(
        text: TextSpan(text: shown, style: DefaultTextStyle.of(context).style),
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: constraints.maxWidth);
      final folded = suffix != null || painter.didExceedMaxLines;
      painter.dispose();
      final label = Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
      final content = suffix == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                Text(suffix),
              ],
            );
      if (!folded) return content;
      return FocusRing(
        radius: 8,
        scale: 1,
        child: InkWell(
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _FullTextDialog(text),
          ),
          child: content,
        ),
      );
    },
  );
}

class _FullTextDialog extends StatefulWidget {
  const _FullTextDialog(this.text);
  final String text;

  @override
  State<_FullTextDialog> createState() => _FullTextDialogState();
}

class _FullTextDialogState extends State<_FullTextDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: SizedBox(
      width: 600,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(event),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(widget.text),
        ),
      ),
    ),
  );
}

bool _canManageModules(LocalStore store, int epoch) =>
    store.profileEpoch == epoch && !store.locked && store.profile.admin;

Future<String?> _installPreparedModule(
  BuildContext context,
  AppRepository repository,
  LocalStore store,
  SourceModule module, {
  ModuleIndexEntry? entry,
}) async {
  final epoch = store.profileEpoch;
  if (!context.mounted || !_canManageModules(store, epoch)) return null;
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (_) => _ModuleDialog(module: module, install: true, entry: entry),
  );
  if (accepted != true ||
      !context.mounted ||
      !_canManageModules(store, epoch)) {
    return null;
  }
  final notice = await applyModuleInstall(repository, store, module);
  if (!context.mounted || !_canManageModules(store, epoch)) return null;
  return notice ?? tr('{0} 已安装', [module.name]);
}

class _ModuleDialog extends StatelessWidget {
  const _ModuleDialog({
    required this.module,
    required this.install,
    this.entry,
  });
  final SourceModule module;
  final bool install;
  final ModuleIndexEntry? entry;

  @override
  Widget build(BuildContext context) {
    final title = !install
        ? module.name
        : module.installed
        ? tr('更新 {0}？', [module.name])
        : tr('安装 {0}？', [module.name]);
    final missing =
        module.pythonCompatibility
            ?.unavailable(conditional: false)
            .isNotEmpty ==
        true;
    final action = module.installed
        ? (missing ? tr('仍要更新') : tr('更新'))
        : (missing ? tr('仍要安装') : tr('安装'));
    if (isAndroidUi(context)) {
      return CineDialogPanel(
        title: title,
        body: _androidModuleFacts(
          context,
          module,
          _moduleFacts(module, install: install, entry: entry),
        ),
        scrollable: false,
        actions: install
            ? [
                CineFilterPill(
                  label: tr('取消'),
                  onPressed: () => Navigator.pop(context, false),
                ),
                CineActionPill(
                  label: action,
                  onPressed: () => Navigator.pop(context, true),
                ),
              ]
            : [_cineModuleClose(context)],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: _ModuleDetails(module: module, install: install, entry: entry),
      actions: [
        if (install) ...[
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('取消')),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ),
        ] else
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context),
              child: Text(tr('关闭')),
            ),
          ),
      ],
    );
  }
}

Widget _closeModuleDialog(BuildContext context) => FocusRing(
  radius: 20,
  child: TextButton(
    onPressed: () => Navigator.pop(context),
    child: Text(tr('关闭')),
  ),
);

class _ModuleMenu extends StatelessWidget {
  const _ModuleMenu({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.actions,
    required this.account,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final List<ModuleCardAction> actions;
  final Widget? account;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final toggle = onToggle;
    return AlertDialog(
      title: Text(module.name),
      content: _ModuleDetails(
        module: module,
        install: false,
        notes: [
          if (module.error.isNotEmpty)
            Text(module.error, style: TextStyle(color: colors.error)),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
          if (account != null || actions.isNotEmpty || toggle != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ?account,
                  if (toggle != null)
                    FocusRing(
                      radius: 20,
                      child: FilledButton.tonalIcon(
                        onPressed: () => toggle(!enabled),
                        icon: Icon(
                          enabled
                              ? Icons.block_rounded
                              : Icons.check_circle_outline_rounded,
                        ),
                        label: Text(enabled ? tr('禁用') : tr('启用')),
                      ),
                    ),
                  for (final action in actions)
                    FocusRing(
                      radius: 20,
                      child: FilledButton.tonalIcon(
                        onPressed: () {
                          Navigator.pop(context);
                          action.run();
                        },
                        icon: Icon(action.icon),
                        label: Text(action.label),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
      actions: [_closeModuleDialog(context)],
    );
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    final android = isAndroidUi(context);
    final title = tr('从地址安装');
    const hint = 'https://…/module.zip';
    final field = FormTextField(
      controller: _controller,
      autofocus: true,
      url: true,
      decoration: android
          ? cineFieldDecoration(context, hint: hint, icon: Icons.link_rounded)
          : const InputDecoration(hintText: hint),
      onSubmitted: (_) => _submit(),
    );
    if (android) {
      return CineDialogPanel(
        title: title,
        body: field,
        actions: [
          CineFilterPill(
            label: tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          CineActionPill(label: tr('下一步'), onPressed: _submit),
        ],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: field,
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(onPressed: _submit, child: Text(tr('下一步'))),
        ),
      ],
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator()),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}
