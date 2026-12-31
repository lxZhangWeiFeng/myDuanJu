import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../app_build.dart';
import '../../local_store.dart';
import '../../playback_preferences.dart';
import '../../resource_settings_editor.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_settings.dart';
import '../shell/shell_metrics.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';

import '../widgets/focus_ring.dart';
import 'appearance_settings.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

typedef _Subpage = ({
  String title,
  WidgetBuilder body,
  bool Function()? canClose,
});

void openUsers(BuildContext context, LocalStore store) => openPage<void>(
  context,
  (_) => SettingsPage(store: store, initialGroup: SettingsGroup.users),
);

Future<void> openProxySettings(BuildContext context, LocalStore store) =>
    openPage<void>(context, (_) => _ProxySettingsPage(store: store));

class _ProxySettingsPage extends StatefulWidget {
  const _ProxySettingsPage({required this.store});
  final LocalStore store;

  @override
  State<_ProxySettingsPage> createState() => _ProxySettingsPageState();
}

class _ProxySettingsPageState extends State<_ProxySettingsPage> {
  ResourceSettingsEditor? _editor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => useCineUi(context)
      ? CineSettingsPane(title: SettingsGroup.proxy.label, content: _content)
      : Scaffold(
          appBar: AppBar(title: Text(SettingsGroup.proxy.label)),
          body: ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              8,
              16,
              math.max(
                24 + MediaQuery.paddingOf(context).bottom,
                ShellMetrics.bottomClearanceOf(context),
              ),
            ),
            children: [_content(context)],
          ),
        );

  Widget _content(BuildContext context) => SettingsSection(
    group: SettingsGroup.proxy,
    store: widget.store,
    editor: _editor!,
    open: (title, body, {canClose}) => _openFullPage(context, title, body),
  );
}

void _openFullPage(BuildContext context, String title, WidgetBuilder body) =>
    openPage<void>(
      context,
      (context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: body(context),
      ),
    );

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.store,
    this.initialGroup = SettingsGroup.appearance,
  });
  final LocalStore store;
  final SettingsGroup initialGroup;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ResourceSettingsEditor? _editor;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'settings-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'settings-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in SettingsGroup.values) FocusNode()];
  late var _group = widget.initialGroup;
  late bool _direct = widget.initialGroup == SettingsGroup.users;
  var _groupOpen = false;
  _Subpage? _subpage;
  FocusNode? _opener;
  var _detailFocused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _editor ??= ResourceSettingsEditor(
      AppScope.of(context).repository,
      widget.store,
    )..load();
  }

  @override
  void dispose() {
    _editor?.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  String _summary(AppScope scope, SettingsGroup group) {
    final store = widget.store;
    final playback = store.playbackPreferences;
    return switch (group) {
      SettingsGroup.appearance => [
        themeModes[store.themeMode] ?? themeModes['system']!,
        scope.systemColorAvailable && store.followSystemColor
            ? tr('系统取色')
            : store.themeColor.label,
        displayModeLabel(store.displayMode),
        tr('玻璃效果：{0}', [glassEffectLabel(store)]),
        if (store.largeTextMode) tr('关怀大字模式'),
      ].join(' · '),
      SettingsGroup.playback => [
        if (Platform.isAndroid)
          playback.androidEngine == AndroidPlayerEngine.mpv
              ? 'mpv'
              : 'ExoPlayer',
        '${playback.speed}×',
        playback.quality == 0 ? tr('自动（优先高清）') : '${playback.quality}P',
      ].join(' · '),
      SettingsGroup.danmaku => [
        playback.danmaku ? tr('开启') : tr('关闭'),
        '${(playback.danmakuScale * 100).round()}%',
      ].join(' · '),
      SettingsGroup.bindings =>
        Platform.isWindows || Platform.isMacOS
            ? tr('老板键、播放器键位与鼠标控制')
            : tr('播放器键位与鼠标控制'),
      SettingsGroup.slacking =>
        Platform.isWindows ? tr('老板键开关、小窗贴边隐藏') : tr('老板键开关'),
      SettingsGroup.download =>
        !store.canDownload
            ? tr('当前用户没有下载权限')
            : [
                store.downloadPreferences.quality == 0
                    ? tr('自动（优先高清）')
                    : '${store.downloadPreferences.quality}P',
                if (_editor!.settings?.downloadConcurrency case final count?)
                  tr('同时下载 {0} 集', [count]),
              ].join(' · '),
      SettingsGroup.proxy =>
        !store.profile.admin
            ? adminOnly
            : switch (_editor!.settings?.proxyMode) {
                'direct' => tr('直连'),
                'manual' => tr('手动代理'),
                'auto' => tr('自动'),
                _ => tr('连接方式、代理地址'),
              },
      SettingsGroup.storage => tr('下载目录、清理缓存、删除全部数据'),
      SettingsGroup.backup =>
        scope.webDavSync?.configured == true
            ? tr('WebDAV 已配置 · 导出与恢复备份')
            : tr('WebDAV 云同步、导出与恢复备份'),
      SettingsGroup.users => tr('当前：{0}', [store.profile.name]),
      SettingsGroup.about =>
        scope.version.isEmpty
            ? tr('版本未知')
            : tr('版本 {0}', [formatDisplayVersion(scope.version)]),
      SettingsGroup.diagnostics => tr('播放调试日记'),
    };
  }

  Widget _section(SettingsGroup group) => SettingsSection(
    group: group,
    store: widget.store,
    editor: _editor!,
    open: _open,
  );

  bool get _busy => _subpage?.canClose?.call() == false;

  void _open(String title, WidgetBuilder body, {bool Function()? canClose}) {
    if (_busy) return;
    final television = AppScope.of(context).television;
    if (television) _opener = FocusManager.instance.primaryFocus;
    setState(() {
      _groupOpen = true;
      _subpage = (title: title, body: body, canClose: canClose);
    });
    if (television) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusDetail());
    }
  }

  void _closeSubpage() {
    if (_busy) return;
    final opener = _opener;
    _opener = null;
    setState(() => _subpage = null);
    if (!AppScope.of(context).television) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (opener != null && opener.context != null) revealFocus(opener);
    });
  }

  void _showGroup(SettingsGroup? group) {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _groupOpen = group != null;
      if (group != SettingsGroup.users) _direct = false;
      if (group != null) _group = group;
      _subpage = null;
      _opener = null;
    });
  }

  void _select(SettingsGroup group) {
    if (_busy || group == _group) return;
    setState(() {
      _direct = false;
      _group = group;
      _subpage = null;
      _opener = null;
    });
  }

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  void _focusDetail() {
    if (!mounted || !AppScope.of(context).television) return;
    if (_detailTarget(resume: false) case final target?) revealFocus(target);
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
    if (_busy) return KeyEventResult.handled;
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_group.index]);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => BackdropGroup(
    child: useCineUi(context) ? _cineSettings(context) : _television(context),
  );

  Widget _cineSettings(BuildContext context) {
    final subpage = _subpage;
    final split = settingsSplit(context);
    final showSection = split || _groupOpen || _direct;
    return PopScope(
      canPop: subpage == null && (split || _direct || !_groupOpen),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else if (!split && _groupOpen) {
          _showGroup(null);
        }
      },
      child: ColoredBox(
        color: AppDesign.of(context).canvas,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (split)
              _SettingsNavigation(
                showBack: subpage == null,
                selected: _group,
                onSelect: _showGroup,
              ),
            Expanded(
              key: const ValueKey('settings-content'),
              child: subpage != null
                  ? Builder(key: ValueKey(subpage.title), builder: subpage.body)
                  : showSection
                  ? CineSettingsPane(
                      title: _group.label,
                      back: !split,
                      scrollKey: _group,
                      content: (_) => KeyedSubtree(
                        key: ValueKey(_group),
                        child: _section(_group),
                      ),
                    )
                  : _settingsMenu(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settingsMenu(BuildContext context) {
    final scope = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.store.appearanceListenable,
        widget.store.sessionListenable,
        widget.store.sourceListenable,
        widget.store.layoutListenable,
        widget.store.historyListenable,
        widget.store.preferencesListenable,
        _editor!,
        ?scope.webDavSync,
      ]),
      builder: (context, _) => CineSettingsPane(
        title: tr('设置'),
        scrollKey: 'settings-home',
        content: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            for (final MapEntry(key: title, value: groups)
                in _settingsGroups.entries)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  CineSectionHeader(title: title),
                  CineGroupedCard(
                    borderRadius: BorderRadius.circular(CineRadius.radiusLG),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        for (final (position, group) in groups.indexed) ...[
                          if (position > 0)
                            const Divider(height: 1, indent: 54, endIndent: 12),
                          CineSettingRow(
                            key: ValueKey('settings-${group.name}'),
                            icon: group.icon,
                            accent: _settingsAccent(context, group),
                            title: group.label,
                            subtitle: _summary(scope, group),
                            onTap: () => _showGroup(group),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _television(BuildContext context) {
    return PopScope(
      canPop: _subpage == null && !_detailFocused,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else {
          revealFocus(_groupFocus[_group.index]);
        }
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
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
  }

  Widget _groupList() {
    final left = televisionInset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(left + 8, 27, 12, 0),
          child: SizedBox(
            height: 48,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                tr('设置'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                left,
                4,
                16,
                math.max(27.0, ShellMetrics.bottomClearanceOf(context)),
              ),
              children: _groupItems(),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _groupItems() => [
    for (final group in SettingsGroup.values)
      if (group.visibleFor(television: true))
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SettingsGroupItem(
            key: ValueKey('settings-${group.name}'),
            label: group.label,
            selected: group == _group,
            focusNode: _groupFocus[group.index],
            autofocus: group == _group,
            onTap: () => _select(group),
            onFocus: () => _select(group),
          ),
        ),
  ];

  Widget _detail() {
    final subpage = _subpage;
    const top = 27.0;
    final right = televisionInset;
    final content = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        8,
        right,
        math.max(27.0, ShellMetrics.bottomClearanceOf(context)),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppLayoutWidth.settings),
          child: _section(_group),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: subpage != null,
          child: ExcludeFocus(
            excluding: subpage != null,
            child: Column(
              key: ValueKey(_group),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DetailHeader(title: _group.label, top: top, right: right),
                Expanded(child: content),
              ],
            ),
          ),
        ),
        if (subpage != null)
          Column(
            key: ValueKey(subpage.title),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DetailHeader(title: subpage.title, top: top, right: right),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: 8, right: right - 16),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: AppLayoutWidth.settings,
                      ),
                      child: subpage.body(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

Map<String, List<SettingsGroup>> get _settingsGroups {
  final sections = <String, List<SettingsGroup>>{};
  for (final group in SettingsGroup.values) {
    if (!group.visibleFor(television: false)) continue;
    final title = switch (group) {
      SettingsGroup.appearance ||
      SettingsGroup.playback ||
      SettingsGroup.bindings ||
      SettingsGroup.danmaku ||
      SettingsGroup.slacking => tr('个性化与体验'),
      SettingsGroup.download ||
      SettingsGroup.storage ||
      SettingsGroup.backup ||
      SettingsGroup.proxy => tr('内容与数据'),
      SettingsGroup.users ||
      SettingsGroup.about ||
      SettingsGroup.diagnostics => tr('账号与系统'),
    };
    (sections[title] ??= []).add(group);
  }
  return sections;
}

Color _settingsAccent(BuildContext context, SettingsGroup group) {
  final (light, dark) = switch (group) {
    SettingsGroup.appearance => (0xFF703BB1, 0xFFBF96F4),
    SettingsGroup.playback => (0xFF295EAF, 0xFF8DB8FF),
    SettingsGroup.danmaku => (0xFF963B76, 0xFFF3A0D0),
    SettingsGroup.download => (0xFF16745D, 0xFF68D5B0),
    SettingsGroup.storage => (0xFF845506, 0xFFF4C16A),
    SettingsGroup.backup => (0xFF2B6598, 0xFF91C9FF),
    SettingsGroup.proxy => (0xFF167078, 0xFF69CFD8),
    SettingsGroup.users => (0xFF944A2D, 0xFFF2AB87),
    SettingsGroup.about => (0xFF514BA8, 0xFFB1ACFF),
    SettingsGroup.diagnostics ||
    SettingsGroup.bindings ||
    SettingsGroup.slacking => (0xFF426477, 0xFFA1C8E3),
  };
  return Color(Theme.of(context).brightness == Brightness.dark ? dark : light);
}

class _SettingsNavigation extends StatelessWidget {
  const _SettingsNavigation({
    required this.showBack,
    required this.selected,
    required this.onSelect,
  });
  final bool showBack;
  final SettingsGroup selected;
  final ValueChanged<SettingsGroup> onSelect;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return SafeArea(
      top: false,
      bottom: false,
      child: SizedBox(
        width: 252,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            16,
            MediaQuery.paddingOf(context).top + 12,
            0,
            ShellMetrics.bottomClearanceOf(context),
          ),
          child: CineGroupedCard(
            borderRadius: BorderRadius.circular(CineRadius.radiusLG),
            padding: const EdgeInsets.all(6),
            child: ListView(
              primary: false,
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Padding(
                    padding: showBack
                        ? EdgeInsets.zero
                        : const EdgeInsetsDirectional.only(start: 10),
                    child: Row(
                      spacing: 4,
                      children: [
                        if (showBack) const CineBackAction(),
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              tr('设置'),
                              style: design.pageTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                for (final (index, section)
                    in _settingsGroups.entries.indexed) ...[
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      10,
                      index == 0 ? 4 : 12,
                      10,
                      4,
                    ),
                    child: Semantics(
                      header: true,
                      child: Text(section.key, style: design.meta),
                    ),
                  ),
                  for (final group in section.value)
                    CineSettingRow(
                      key: ValueKey('settings-nav-${group.name}'),
                      title: group.label,
                      icon: group.icon,
                      accent: _settingsAccent(context, group),
                      selected: group == selected,
                      onTap: () => onSelect(group),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.top,
    required this.right,
  });
  final String title;
  final double top;
  final double right;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(24, top, right, 0),
    child: SizedBox(
      height: 48,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          header: true,
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    ),
  );
}
