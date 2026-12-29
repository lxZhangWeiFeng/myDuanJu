part of '../../settings/settings_page.dart';

const _settingsGroups = [
  [SettingsGroup.appearance, SettingsGroup.playback, SettingsGroup.danmaku],
  [
    SettingsGroup.download,
    SettingsGroup.storage,
    SettingsGroup.backup,
    SettingsGroup.proxy,
  ],
  [SettingsGroup.users, SettingsGroup.about, SettingsGroup.diagnostics],
];

String _settingsSectionTitle(int index) => switch (index) {
  0 => tr('个性化与体验'),
  1 => tr('内容与数据'),
  _ => tr('账号与系统'),
};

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

extension _AndroidSettingsPresentation on _SettingsPageState {
  Widget _androidSettings(BuildContext context) {
    final subpage = _subpage;
    final split = settingsSplit(context);
    final direct = widget.initialGroup == SettingsGroup.users;
    final showSection = split || _androidGroupOpen || direct;
    return PopScope(
      canPop: subpage == null && (split || direct || !_androidGroupOpen),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_subpage != null) {
          _closeSubpage();
        } else if (!split && _androidGroupOpen) {
          _showAndroidGroup(null);
        }
      },
      child: ColoredBox(
        color: AndroidDesign.of(context).canvas,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (split)
              _AndroidSettingsNavigation(
                selected: _group,
                onSelect: _showAndroidGroup,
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
                  : _androidMenu(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _androidMenu(BuildContext context) {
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
            for (final (index, groups) in _settingsGroups.indexed)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  CineSectionHeader(title: _settingsSectionTitle(index)),
                  CineGroupedCard(
                    borderRadius: BorderRadius.circular(CineRadius.radiusLG),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        for (final (position, group) in groups.indexed) ...[
                          if (position > 0)
                            const Divider(height: 1, indent: 54, endIndent: 12),
                          CineSettingRow(
                            key: ValueKey('android-settings-${group.name}'),
                            icon: group.icon,
                            accent: _settingsAccent(context, group),
                            title: group.label,
                            subtitle: _androidSummary(scope, group),
                            onTap: () => _showAndroidGroup(group),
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

  String _androidSummary(AppScope scope, SettingsGroup group) {
    final store = widget.store;
    final playback = store.playbackPreferences;
    return switch (group) {
      SettingsGroup.appearance => [
        themeModes[store.themeMode] ?? themeModes['system']!,
        scope.systemColorAvailable && store.followSystemColor
            ? tr('系统取色')
            : store.themeColor.label,
        tr('玻璃效果：{0}', [glassEffectLabel(store)]),
        if (store.largeTextMode) tr('关怀大字模式'),
      ].join(' · '),
      SettingsGroup.playback => [
        playback.androidEngine == AndroidPlayerEngine.mpv ? 'mpv' : 'ExoPlayer',
        '${playback.speed}×',
        playback.quality == 0 ? tr('自动（优先高清）') : '${playback.quality}P',
      ].join(' · '),
      SettingsGroup.danmaku => [
        playback.danmaku ? tr('开启') : tr('关闭'),
        '${(playback.danmakuScale * 100).round()}%',
      ].join(' · '),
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
                _ => _summary(group),
              },
      SettingsGroup.backup =>
        scope.webDavSync?.configured == true
            ? tr('WebDAV 已配置 · 导出与恢复备份')
            : _summary(group),
      _ => _summary(group),
    };
  }
}

class _AndroidSettingsNavigation extends StatelessWidget {
  const _AndroidSettingsNavigation({
    required this.selected,
    required this.onSelect,
  });
  final SettingsGroup selected;
  final ValueChanged<SettingsGroup> onSelect;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    return SafeArea(
      top: false,
      bottom: false,
      child: SizedBox(
        width: 240,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            16,
            MediaQuery.paddingOf(context).top + 12,
            0,
            AndroidShellMetrics.bottomClearanceOf(context),
          ),
          child: CineGroupedCard(
            borderRadius: BorderRadius.circular(CineRadius.radiusLG),
            padding: const EdgeInsets.all(6),
            child: ListView(
              primary: false,
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              children: [
                Row(
                  spacing: 4,
                  children: [
                    const CineBackAction(),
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
                for (final (index, groups) in _settingsGroups.indexed) ...[
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      10,
                      index == 0 ? 4 : 12,
                      10,
                      4,
                    ),
                    child: Semantics(
                      header: true,
                      child: Text(
                        _settingsSectionTitle(index),
                        style: design.meta,
                      ),
                    ),
                  ),
                  for (final group in groups)
                    CineSettingRow(
                      key: ValueKey('android-settings-nav-${group.name}'),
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
