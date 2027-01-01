import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_build.dart';
import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../download_preferences.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../mini_edge_snap.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../window_on_top.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_settings.dart';
import '../app_scope.dart';
import '../player/danmaku_settings.dart';
import '../terms_page.dart';
import '../theme/app_design.dart';
import '../users/users_view.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'appearance_settings.dart';
import 'backup_actions.dart';
import 'boss_key_tile.dart';
import 'diary_view.dart';
import 'settings_rows.dart';
import 'player_bindings_settings.dart';
import 'storage_view.dart';
import 'webdav_card.dart';

enum SettingsGroup {
  appearance('外观', Icons.palette_outlined),
  playback('播放', Icons.play_arrow_rounded),
  bindings('控制', Icons.keyboard_outlined),
  danmaku('弹幕', Icons.subtitles_outlined),
  slacking('摸鱼', Icons.set_meal_outlined),
  download('下载', Icons.download_rounded),
  storage('存储', Icons.folder_outlined),
  backup('备份', Icons.cloud_sync_outlined),
  proxy('代理', Icons.language_rounded),
  users('用户', Icons.manage_accounts_outlined),
  about('关于', Icons.info_outline_rounded),
  diagnostics('诊断', Icons.receipt_long_outlined);

  const SettingsGroup(this._label, this.icon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;

  bool visibleFor({required bool television}) => switch (this) {
    bindings => desktopPlatform && !television,
    slacking => Platform.isWindows || Platform.isMacOS,
    _ => true,
  };
}

typedef OpenSubpage =
    void Function(
      String title,
      WidgetBuilder body, {
      bool Function()? canClose,
    });

String get adminOnly => tr('需要管理员');
String get _noDownload => tr('当前用户没有下载权限');
Map<String, String> get _proxyModes => {
  'auto': tr('自动'),
  'direct': tr('直连'),
  'manual': tr('手动代理'),
};
Map<String, String> get _sourceProxyModes => {
  'follow': tr('跟随全局'),
  ..._proxyModes,
};
const _counts = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6'};
Map<AndroidPlayerEngine, String> get _androidEngines => {
  AndroidPlayerEngine.exoplayer: tr('ExoPlayer（默认）'),
  AndroidPlayerEngine.mpv: tr('mpv（兼容）'),
};
Map<TelevisionDecoder, String> get _exoDecoders => {
  TelevisionDecoder.optimized: tr('默认（硬解优先）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _decoders => {
  TelevisionDecoder.optimized: tr('默认'),
  TelevisionDecoder.hardware: tr('硬解（兼容）'),
  TelevisionDecoder.software: tr('软解（兼容）'),
};
Map<TelevisionDecoder, String> get _iosDecoders => {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: tr('硬解（直通）'),
};
Map<TelevisionDecoder, String> get _androidDecoders => {
  ..._decoders,
  TelevisionDecoder.hardwareDirect: tr('硬解（直通）'),
};
List<List<(String, String)>> get _links => [
  [
    (tr('GitHub · 重建版'), const String.fromEnvironment('PROJECT_URL')),
    (tr('GitHub · 原作者'), 'https://github.com/fish2018'),
  ],
  [
    (tr('Telegram · 交流群组'), const String.fromEnvironment('TELEGRAM_GROUP_URL')),
    (
      tr('Telegram · 更新频道'),
      const String.fromEnvironment('TELEGRAM_CHANNEL_URL'),
    ),
  ],
  [(tr('感谢赞助 · mnyyds'), 'https://github.com/mnyyds')],
];

class SettingsSection extends StatefulWidget {
  const SettingsSection({
    super.key,
    required this.group,
    required this.store,
    required this.editor,
    required this.open,
  });
  final SettingsGroup group;
  final LocalStore store;
  final ResourceSettingsEditor editor;
  final OpenSubpage open;

  @override
  State<SettingsSection> createState() => _SettingsSectionState();
}

class _SettingsSectionState extends State<SettingsSection> {
  bool _changingExportSettings = false;

  SettingsGroup get group => widget.group;
  LocalStore get store => widget.store;
  ResourceSettingsEditor get editor => widget.editor;
  OpenSubpage get open => widget.open;

  Future<void> _saveResource(BuildContext context, ResourceSettings settings) =>
      saveSetting(context, () => editor.save(settings));

  List<Listenable> _storeListenables() => switch (group) {
    SettingsGroup.appearance => [
      store.appearanceListenable,
      store.historyListenable,
      store.layoutListenable,
      store.preferencesListenable,
    ],
    SettingsGroup.playback ||
    SettingsGroup.danmaku ||
    SettingsGroup.bindings => [store.preferencesListenable],
    SettingsGroup.download => [
      store.preferencesListenable,
      store.sessionListenable,
    ],
    SettingsGroup.storage ||
    SettingsGroup.backup ||
    SettingsGroup.proxy => [store.sessionListenable],
    SettingsGroup.users => [store.sessionListenable],
    SettingsGroup.about => [
      store.appearanceListenable,
      store.sessionListenable,
    ],
    SettingsGroup.slacking || SettingsGroup.diagnostics => const [],
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([..._storeListenables(), editor]),
    builder: (context, _) => group == SettingsGroup.appearance
        ? AppearanceSettings(store: store)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: switch (group) {
              SettingsGroup.playback => _playback(context),
              SettingsGroup.danmaku => _danmaku(context),
              SettingsGroup.bindings => [PlayerBindingsSettings(store: store)],
              SettingsGroup.slacking => _slacking(context),
              SettingsGroup.download => _download(context),
              SettingsGroup.storage => _storage(),
              SettingsGroup.backup => _backup(),
              SettingsGroup.proxy => _proxy(context),
              SettingsGroup.users => [UsersView(store: store, open: open)],
              SettingsGroup.about => _about(context),
              SettingsGroup.diagnostics => _diagnostics(context),
              _ => const [],
            },
          ),
  );

  Widget? _editorError() => switch (editor.error) {
    final error? => SettingsTile(
      title: tr('无法读取网络与下载设置'),
      subtitle: error,
      trailing: const Icon(Icons.refresh_rounded),
      onTap: editor.load,
    ),
    null => null,
  };

  String? _resourceHint(BuildContext context, String? hint) {
    if (!store.profile.admin) return adminOnly;
    if (!useCineUi(context)) return hint;
    if (editor.saving) return tr('正在保存…');
    if (editor.error != null && editor.settings == null) {
      return tr('无法读取网络与下载设置');
    }
    return editor.settings == null ? tr('正在加载…') : hint;
  }

  List<Widget> _danmaku(BuildContext context) {
    final preferences = store.playbackPreferences;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('显示弹幕'),
            subtitle: tr('与播放页的弹幕开关同步'),
            value: preferences.danmaku,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(danmaku: value)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: DanmakuSettings(
              preferences: preferences,
              save: savePreferences,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _playback(BuildContext context) {
    final preferences = store.playbackPreferences;
    final television = AppScope.of(context).television;
    final resource = editor.settings;
    final editable = resource != null && !editor.saving;
    void savePreferences(PlaybackPreferences next) =>
        saveSetting(context, () => store.setPlaybackPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<double>(
            title: tr('默认倍速'),
            subtitle: tr('与播放器内设置同步'),
            options: {for (final speed in playbackSpeeds) speed: '${speed}x'},
            value: preferences.speed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(speed: speed)),
          ),
          ValueTile<double>(
            title: tr('长按倍速'),
            subtitle: tr('按住画面或方向键时临时使用的倍速'),
            options: {for (final speed in boostSpeeds) speed: '${speed}x'},
            value: preferences.boostSpeed,
            onChanged: (speed) =>
                savePreferences(preferences.copyWith(boostSpeed: speed)),
          ),
          ValueTile<int>(
            title: tr('默认清晰度'),
            subtitle: tr('指定清晰度不可用时，使用源站可用画质'),
            options: {
              for (final quality in {
                ...DownloadPreferences.qualities,
                preferences.quality,
              }.toList()..sort((a, b) => b - a))
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
            },
            value: preferences.quality,
            onChanged: (quality) =>
                savePreferences(preferences.copyWith(quality: quality)),
          ),
        ],
      ),
      SettingsCard(
        children: [
          if (Platform.isAndroid)
            ValueTile<AndroidPlayerEngine>(
              title: tr('播放内核'),
              subtitle: tr(
                'ExoPlayer 占用更低、支持单实例无感连播；播放失败会自动改用 mpv，也可手动切换，下次打开视频时生效',
              ),
              options: _androidEngines,
              value: preferences.androidEngine,
              onChanged: (engine) =>
                  savePreferences(preferences.copyWith(androidEngine: engine)),
            ),
          ValueTile<TelevisionDecoder>(
            title: tr('解码方式'),
            subtitle: Platform.isIOS
                ? tr('默认和硬解直通支持画中画，遇到播放问题可切换兼容模式。下次打开视频时生效')
                : Platform.isAndroid &&
                      preferences.androidEngine == AndroidPlayerEngine.exoplayer
                ? tr('硬解失败会自动回退系统软解，画面异常时可手动切换软解。下次打开视频时生效')
                : tr('有声音没画面或卡顿时可换兼容方式，下次打开视频时生效'),
            options: Platform.isAndroid
                ? (preferences.androidEngine == AndroidPlayerEngine.exoplayer
                      ? _exoDecoders
                      : _androidDecoders)
                : Platform.isIOS
                ? _iosDecoders
                : _decoders,
            value:
                Platform.isAndroid &&
                    preferences.androidEngine ==
                        AndroidPlayerEngine.exoplayer &&
                    preferences.televisionDecoder != TelevisionDecoder.software
                ? TelevisionDecoder.optimized
                : preferences.televisionDecoder,
            onChanged: (decoder) => savePreferences(
              preferences.copyWith(televisionDecoder: decoder),
            ),
          ),
          if (Platform.isAndroid) const _RenderingTile(),
          if (!Platform.isAndroid ||
              preferences.androidEngine == AndroidPlayerEngine.mpv)
            SwitchTile(
              title: tr('预开下一集'),
              subtitle: tr('提前打开下一集的播放器，切集无需等待'),
              value: preferences.preopens(television: television),
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(preopen: value)),
            ),
          ?_editorError(),
          SwitchTile(
            title: tr('过滤 HLS 插播广告'),
            subtitle: _resourceHint(
              context,
              tr('播放和下载时跳过 m3u8 中的插播广告切片；如个别视频缺段可关闭，下次打开或新建下载时生效'),
            ),
            value: resource?.filterHlsAds ?? true,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    resource.copyWith(filterHlsAds: value),
                  )
                : null,
          ),
          if (!television)
            SwitchTile(
              title: tr('横屏视频也使用竖屏样式'),
              subtitle: Platform.isAndroid || Platform.isIOS
                  ? tr('竖屏观看横屏视频时画面居中，上下滑动切集，点选集右边的按钮进入全屏')
                  : tr('窗口竖长时横屏视频画面居中，滚轮切集，点选集右边的按钮进入全屏'),
              value: preferences.portraitStyleForWide,
              onChanged: (value) => savePreferences(
                preferences.copyWith(portraitStyleForWide: value),
              ),
            ),
          if (!television)
            SwitchTile(
              title: tr('点开剧集直接播放'),
              subtitle: tr('跳过详情页直接进入播放，返回时回到列表'),
              value: preferences.directPlay,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(directPlay: value)),
            ),
        ],
      ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('双击快退/快进'),
              subtitle: tr('左侧双击快退，右侧双击快进，关闭时均为暂停'),
              value: preferences.doubleTapSeek,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(doubleTapSeek: value)),
            ),
            SwitchTile(
              title: tr('单击屏幕暂停/播放'),
              subtitle: tr('横屏和平板播放时单击画面暂停或继续播放；关闭时单击仅显示或隐藏播控'),
              value: preferences.tapToPause,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(tapToPause: value)),
            ),
            SwitchTile(
              title: tr('滑动调节亮度/音量'),
              subtitle: tr('左侧上下滑动调整亮度，右侧上下滑动调整音量'),
              value: preferences.swipeLevels,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(swipeLevels: value)),
            ),
            SwitchTile(
              title: tr('上下滑动切换剧集'),
              subtitle: preferences.swipeLevels
                  ? tr('需先关闭滑动调节亮度/音量')
                  : tr('横屏全屏时上滑播放下一集，下滑播放上一集'),
              value: preferences.swipeEpisodes,
              onChanged: preferences.swipeLevels
                  ? null
                  : (value) => savePreferences(
                      preferences.copyWith(swipeEpisodes: value),
                    ),
            ),
            SwitchTile(
              title: tr('竖屏自动隐藏播控'),
              subtitle: tr('竖屏播放几秒后隐藏标题、进度条和选集，单击暂停时重新显示'),
              value: preferences.autoHideControls,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoHideControls: value),
              ),
            ),
            SwitchTile(
              title: tr('状态栏跟随播控隐藏'),
              subtitle: preferences.autoHideControls
                  ? tr('播控隐藏时一起收起系统状态栏和导航栏')
                  : tr('需先打开竖屏自动隐藏播控'),
              value: preferences.hideSystemBars,
              onChanged: preferences.autoHideControls
                  ? (value) => savePreferences(
                      preferences.copyWith(hideSystemBars: value),
                    )
                  : null,
            ),
            SwitchTile(
              title: tr('横屏底部进度线'),
              subtitle: tr('横屏全屏播控隐藏后，在画面底边保留一条细进度线'),
              value: preferences.progressLine,
              onChanged: (value) =>
                  savePreferences(preferences.copyWith(progressLine: value)),
            ),
          ],
        ),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('全屏显示时间'),
            subtitle: tr('全屏播放时在画面顶部显示当前时间'),
            value: preferences.showClock,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showClock: value)),
          ),
          SwitchTile(
            title: tr('全屏显示网速'),
            subtitle: tr('全屏播放时在画面顶部显示当前下载速度'),
            value: preferences.showNetworkSpeed,
            onChanged: (value) =>
                savePreferences(preferences.copyWith(showNetworkSpeed: value)),
          ),
        ],
      ),
      if (MediaControls.backgroundToggleSupported || !television)
        SettingsCard(
          children: [
            if (MediaControls.backgroundToggleSupported)
              SwitchTile(
                title: tr('后台播放'),
                subtitle: Platform.isAndroid || Platform.isIOS
                    ? tr('离开应用或锁屏后继续播放，可在通知栏、锁屏和耳机上控制')
                    : tr('最小化后继续播放，可用键盘媒体键和系统媒体控件控制'),
                value: preferences.backgroundPlayback,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(backgroundPlayback: value),
                ),
              ),
            if (!television)
              SwitchTile(
                title: tr('退出播放页后继续播放'),
                subtitle: tr('播放中返回主界面时保持音频播放，在底部显示控制条'),
                value: preferences.keepPlayingOnExit,
                onChanged: (value) => savePreferences(
                  preferences.copyWith(keepPlayingOnExit: value),
                ),
              ),
          ],
        ),
      if ((Platform.isAndroid || Platform.isIOS) && !television)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('离开应用时自动小窗'),
              subtitle: tr('播放中回到桌面时自动进入画中画'),
              value: preferences.autoPictureInPicture,
              onChanged: (value) => savePreferences(
                preferences.copyWith(autoPictureInPicture: value),
              ),
            ),
          ],
        ),
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux)
        SettingsCard(
          children: [
            ValueListenableBuilder(
              valueListenable: windowOnTop,
              builder: (context, enabled, _) => SwitchTile(
                title: tr('窗口置顶'),
                subtitle: tr('窗口始终显示在其他窗口上方，重启应用后仍然生效'),
                value: enabled,
                onChanged: (value) =>
                    saveSetting(context, () => setWindowOnTop(value)),
              ),
            ),
            if (Platform.isWindows)
              ValueListenableBuilder(
                valueListenable: miniWindowOnTop,
                builder: (context, enabled, _) => SwitchTile(
                  title: tr('小窗置顶'),
                  subtitle: tr('进入小窗播放时自动置顶窗口，关闭后小窗不再强制置顶'),
                  value: enabled,
                  onChanged: (value) =>
                      saveSetting(context, () => setMiniWindowOnTop(value)),
                ),
              ),
          ],
        ),
    ];
  }

  List<Widget> _slacking(BuildContext context) => [
    SettingsCard(
      children: [
        const BossKeySwitchTile(),
        if (Platform.isWindows)
          ValueListenableBuilder(
            valueListenable: miniEdgeSnap,
            builder: (context, enabled, _) => SwitchTile(
              title: tr('小窗贴边隐藏'),
              subtitle: tr('小窗拖到屏幕边缘时自动收起，鼠标移到边缘展开'),
              value: enabled,
              onChanged: (value) =>
                  saveSetting(context, () => setMiniEdgeSnap(value)),
            ),
          ),
        if (Platform.isWindows)
          ListenableBuilder(
            listenable: Listenable.merge([miniEdgeSnap, miniEdgePause]),
            builder: (context, _) => SwitchTile(
              title: tr('贴边自动暂停'),
              subtitle: tr('小窗贴边收起时暂停播放，展开后继续'),
              value: miniEdgePause.value,
              onChanged: miniEdgeSnap.value
                  ? (value) =>
                        saveSetting(context, () => setMiniEdgePause(value))
                  : null,
            ),
          ),
      ],
    ),
  ];

  List<Widget> _download(BuildContext context) {
    final canDownload = store.canDownload;
    final preferences = store.downloadPreferences;
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    void savePreferences(DownloadPreferences next) =>
        saveSetting(context, () => store.setDownloadPreferences(next));
    return [
      SettingsCard(
        children: [
          ValueTile<int>(
            title: tr('默认画质'),
            subtitle: canDownload ? tr('指定画质不可用时，使用源站可用画质') : _noDownload,
            options: {
              for (final quality in DownloadPreferences.qualities)
                quality: quality == 0 ? tr('自动（优先高清）') : '${quality}P',
            },
            value: preferences.quality,
            onChanged: canDownload
                ? (quality) =>
                      savePreferences(preferences.copyWith(quality: quality))
                : null,
          ),
          SwitchTile(
            title: tr('默认包含 VIP 集'),
            subtitle: canDownload
                ? tr('VIP 集可能仅提供试看内容，下载前仍可调整选择')
                : _noDownload,
            value: preferences.includeVip,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(includeVip: value))
                : null,
          ),
          SwitchTile(
            title: tr('仅 Wi-Fi 下载'),
            subtitle: tr('移动网络下暂停活动下载，并拦截新建或恢复下载任务'),
            value: preferences.wifiOnly,
            onChanged: canDownload
                ? (value) =>
                      savePreferences(preferences.copyWith(wifiOnly: value))
                : null,
          ),
          ValueTile<int>(
            title: tr('HLS 分片并发'),
            subtitle: tr('播放期间会自动降低下载并发'),
            options: {for (var value = 1; value <= 8; value++) value: '$value'},
            value: preferences.hlsConcurrency,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(hlsConcurrency: value),
                  )
                : null,
          ),
          ValueTile<int>(
            title: tr('下载速度上限'),
            subtitle: tr('0 表示不限速，单位 KB/s'),
            options: {
              0: tr('不限速'),
              512: '512 KB/s',
              1024: '1 MB/s',
              2048: '2 MB/s',
              5120: '5 MB/s',
              10240: '10 MB/s',
              if (!const {
                0,
                512,
                1024,
                2048,
                5120,
                10240,
              }.contains(preferences.speedLimitKBps))
                preferences.speedLimitKBps:
                    '${preferences.speedLimitKBps} KB/s',
            },
            value: preferences.speedLimitKBps,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(speedLimitKBps: value),
                  )
                : null,
          ),
          SwitchTile(
            title: tr('下载时同时缓存弹幕'),
            subtitle: canDownload
                ? tr('支持弹幕的站源在视频下载完成后自动缓存弹幕，离线播放时优先使用')
                : _noDownload,
            value: preferences.downloadDanmaku,
            onChanged: canDownload
                ? (value) => savePreferences(
                    preferences.copyWith(downloadDanmaku: value),
                  )
                : null,
          ),
        ],
      ),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<int>(
            title: tr('同时下载数量'),
            subtitle: _resourceHint(context, null),
            options: _counts,
            value: settings?.downloadConcurrency,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadConcurrency: value),
                  )
                : null,
          ),
          SwitchTile(
            title: tr('按站源分类保存'),
            subtitle: _resourceHint(context, tr('新任务放入各站源的子目录，已有下载继续使用原位置')),
            value: settings?.downloadBySource ?? false,
            onChanged: editable
                ? (value) => _saveResource(
                    context,
                    settings.copyWith(downloadBySource: value),
                  )
                : null,
          ),
        ],
      ),
      if (Platform.isAndroid)
        SettingsCard(
          children: [
            SwitchTile(
              title: tr('下载完成后自动导出'),
              subtitle: canDownload
                  ? tr('导出到 Movies/剧名/，相册和文件管理器可见，卸载后保留')
                  : _noDownload,
              value: store.autoExport,
              onChanged: canDownload && !_changingExportSettings
                  ? (value) => _setAutoExport(context, value)
                  : null,
            ),
            SwitchTile(
              title: tr('自动导出后删除 App 内副本'),
              subtitle: canDownload ? tr('删除后 App 内不能再离线播放') : _noDownload,
              value: store.deleteAfterAutoExport,
              onChanged: canDownload && !_changingExportSettings
                  ? (value) =>
                        _setDeleteAfterExport(context, value, automatic: true)
                  : null,
            ),
            SwitchTile(
              title: tr('手动导出后删除 App 内副本'),
              subtitle: canDownload ? tr('在已下载剧页「编辑」里点「导出」后删除') : _noDownload,
              value: store.deleteAfterManualExport,
              onChanged: canDownload && !_changingExportSettings
                  ? (value) =>
                        _setDeleteAfterExport(context, value, automatic: false)
                  : null,
            ),
          ],
        ),
      if (Platform.isIOS) _Note(tr('iOS 下载和媒体处理需要保持应用在前台；切到后台会暂停，回到前台后可继续。')),
    ];
  }

  bool _exportSettingsAllowed(LocalStore owner, int epoch) =>
      mounted &&
      identical(store, owner) &&
      owner.profileEpoch == epoch &&
      owner.canDownload;

  Future<void> _changeExportSettings(
    BuildContext context,
    Future<void> Function(LocalStore owner, int epoch) change,
  ) async {
    if (_changingExportSettings || !context.mounted || !store.canDownload) {
      return;
    }
    final owner = store;
    final epoch = owner.profileEpoch;
    setState(() => _changingExportSettings = true);
    try {
      await change(owner, epoch);
    } catch (failure) {
      if (context.mounted && _exportSettingsAllowed(owner, epoch)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted) setState(() => _changingExportSettings = false);
    }
  }

  Future<void> _setDeleteAfterExport(
    BuildContext context,
    bool value, {
    required bool automatic,
  }) => _changeExportSettings(context, (owner, epoch) async {
    if (value &&
        !await showCineConfirm(
          context,
          title: automatic
              ? tr('开启自动导出后删除 App 内副本？')
              : tr('开启手动导出后删除 App 内副本？'),
          message: tr('导出成功后将删除 App 内的副本，无法再在 App 内离线播放。'),
          action: tr('开启'),
          danger: true,
        )) {
      return;
    }
    if (!context.mounted || !_exportSettingsAllowed(owner, epoch)) return;
    if (automatic) {
      await owner.setDeleteAfterAutoExport(value);
    } else {
      await owner.setDeleteAfterManualExport(value);
    }
  });

  Future<void> _setAutoExport(BuildContext context, bool value) =>
      _changeExportSettings(context, (owner, epoch) async {
        final granted = !value || await AppDevice.requestVideoExport();
        if (!context.mounted || !_exportSettingsAllowed(owner, epoch)) return;
        if (!granted) throw AppFailure(tr('未获得存储权限，无法自动导出'));
        await owner.setAutoExport(value);
      });

  List<Widget> _storage() => [
    if (!store.canDownload) _Note(_noDownload),
    StorageView(store: store),
  ];

  List<Widget> _backup() => [
    WebDavCard(store: store),
    _BackupCard(store: store),
    _Note(tr('WebDAV 仅同步当前用户的追剧、追剧更新状态、观看记录和搜索历史，密码仅保存在本机，不会进入备份文件。')),
  ];

  List<Widget> _proxy(BuildContext context) {
    final settings = editor.settings;
    final editable = settings != null && !editor.saving;
    final mode = settings?.proxyMode;
    return [
      if (settings != null && settings.warning.isNotEmpty)
        _Note(settings.warning),
      SettingsCard(
        children: [
          ?_editorError(),
          ValueTile<String>(
            title: tr('连接方式'),
            subtitle: _resourceHint(context, switch (mode) {
              'auto' when settings!.systemProxyStatus.isNotEmpty =>
                settings.systemProxyStatus,
              'auto' => tr('使用系统静态代理；未配置时使用环境变量或直连'),
              _ => null,
            }),
            options: _proxyModes,
            value: mode,
            onChanged: editable
                ? (value) => value == 'manual'
                      ? _editProxy(context, settings)
                      : _saveResource(
                          context,
                          settings.copyWith(proxyMode: value),
                        )
                : null,
          ),
          if (mode == 'manual')
            SettingsTile(
              title: tr('代理地址'),
              subtitle: _resourceHint(
                context,
                tr('支持 HTTP、HTTPS、SOCKS5；仅保存在本机，不进入配置备份'),
              ),
              value: settings!.proxyUrl.isEmpty ? tr('未设置') : tr('已设置'),
              enabled: editable,
              onTap: () => _editProxy(context, settings),
            ),
        ],
      ),
      if (settings != null) ..._sourceProxies(context, settings, editable),
    ];
  }

  List<Widget> _sourceProxies(
    BuildContext context,
    ResourceSettings settings,
    bool editable,
  ) {
    final groups = <String, String>{
      'telegram': 'Telegram',
      for (final site in SourceSite.allValues) site.groupId: site.groupName,
    };
    if (groups.isEmpty) return const [];
    return [
      _Note(tr('站源单独设置后，该站源的请求、播放与下载优先使用这里的方式')),
      SettingsCard(
        children: [
          for (final MapEntry(key: group, value: name) in groups.entries) ...[
            ValueTile<String>(
              title: name,
              subtitle: useCineUi(context)
                  ? _resourceHint(context, null)
                  : null,
              options: _sourceProxyModes,
              value: settings.sourceProxies[group]?.mode ?? 'follow',
              onChanged: editable
                  ? (value) => switch (value) {
                      'manual' => _editSourceProxy(context, settings, group),
                      'follow' => _saveResource(
                        context,
                        settings.withSourceProxy(group, null),
                      ),
                      _ => _saveResource(
                        context,
                        settings.withSourceProxy(group, SourceProxy(value)),
                      ),
                    }
                  : null,
            ),
            if (settings.sourceProxies[group]?.mode == 'manual')
              SettingsTile(
                title: tr('{0} · 代理地址', [name]),
                value: tr('已设置'),
                enabled: editable,
                onTap: () => _editSourceProxy(context, settings, group),
              ),
          ],
        ],
      ),
    ];
  }

  Future<void> _editSourceProxy(
    BuildContext context,
    ResourceSettings settings,
    String group,
  ) async {
    final address = await showDialog<String>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) =>
          _ProxyDialog(initial: settings.sourceProxies[group]?.url ?? ''),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.withSourceProxy(group, SourceProxy('manual', address)),
    );
  }

  Future<void> _editProxy(
    BuildContext context,
    ResourceSettings settings,
  ) async {
    final address = await showDialog<String>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => _ProxyDialog(initial: settings.proxyUrl),
    );
    if (address == null || !context.mounted) return;
    await _saveResource(
      context,
      settings.copyWith(proxyMode: 'manual', proxyUrl: address),
    );
  }

  List<Widget> _about(BuildContext context) {
    final version = formatDisplayVersion(AppScope.of(context).version);
    final versionLabel = version.isEmpty ? tr('版本未知') : tr('版本 {0}', [version]);
    final cine = useCineUi(context);
    return [
      if (cine)
        _AppIdentityCard(version: versionLabel)
      else
        SettingsCard(
          children: [SettingsTile(title: appName, value: versionLabel)],
        ),
      if (cine)
        SettingsCard(
          children: [
            SettingsTile(
              title: tr('使用条款'),
              icon: Icons.description_outlined,
              onTap: () => open(tr('使用条款'), (_) => const CineTermsDocument()),
            ),
          ],
        ),
      for (final links in _links)
        if (links.any((link) => link.$2.isNotEmpty))
          SettingsCard(
            children: [
              for (final (title, url) in links)
                if (url.isNotEmpty)
                  SettingsTile(
                    title: title,
                    subtitle: url.replaceFirst('https://', ''),
                    onTap: () => _openLink(context, url),
                  ),
            ],
          ),
    ];
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (opened) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('无法打开浏览器，链接已复制'))));
    }
  }

  List<Widget> _diagnostics(BuildContext context) => [
    SettingsCard(
      children: [
        SettingsTile(
          title: tr('播放调试日记'),
          subtitle: useCineUi(context)
              ? tr('筛选、复制或导出应用与播放器日志')
              : tr('查看并复制应用运行与播放器的详细事件日志'),
          onTap: () => open(tr('播放调试日记'), (_) => const DiaryView()),
        ),
      ],
    ),
  ];
}

class _AppIdentityCard extends StatelessWidget {
  const _AppIdentityCard({required this.version});
  final String version;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return CineGroupedCard(
      borderRadius: BorderRadius.circular(CineRadius.radiusLG),
      child: Row(
        spacing: 14,
        children: [
          const CineSettingIcon(Icons.play_circle_fill_rounded, size: 60),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                Semantics(
                  header: true,
                  child: Text(appName, style: design.displayTitle),
                ),
                CineBadge(label: version, tone: CineBadgeTone.accent),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.store});
  final LocalStore store;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = failure is StateError ? failure.message : '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.store.profile.admin;
    return SettingsCard(
      children: [
        SettingsTile(
          title: tr('导出备份'),
          subtitle: admin
              ? tr('备份用户、追剧、观看记录和设置。已安装的站源会随 ZIP 一起保存，不含视频。')
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => exportBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: tr('恢复备份'),
          subtitle: admin
              ? tr('支持 ZIP 和旧版 JSON 备份。保留下载的视频和已有站源，可安装缺少的站源。')
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () => _run(() => restoreBackupFile(context, widget.store)),
        ),
        SettingsTile(
          title: tr('仅恢复站源'),
          subtitle: admin
              ? tr('从 ZIP 补装缺少的站源。旧版 JSON 使用本机订阅源。保留当前用户、记录和设置。')
              : adminOnly,
          enabled: admin && !_busy,
          onTap: () =>
              _run(() => restoreBackupModulesFile(context, widget.store)),
        ),
      ],
    );
  }
}

class _RenderingTile extends StatefulWidget {
  const _RenderingTile();

  @override
  State<_RenderingTile> createState() => _RenderingTileState();
}

class _RenderingTileState extends State<_RenderingTile> {
  bool? _compatible;
  bool _switching = false;

  @override
  void initState() {
    super.initState();
    AppDevice.compatibleRendering().then((value) {
      if (mounted) setState(() => _compatible = value);
    });
  }

  Future<void> _switch(bool enabled) async {
    if (_switching || _compatible == null) return;
    setState(() => _switching = true);
    try {
      await _confirmSwitch(enabled);
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _confirmSwitch(bool enabled) async {
    final title = enabled ? tr('开启兼容渲染模式？') : tr('关闭兼容渲染模式？');
    final message = tr('需要重启应用才能生效，正在进行的下载会中断。');
    final action = tr('立即重启');
    final accepted = useCineUi(context)
        ? await showCineConfirm(
            context,
            title: title,
            message: message,
            action: action,
          )
        : await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(title),
              content: Text(message),
              actions: [
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: Text(tr('取消')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: Text(action),
                  ),
                ),
              ],
            ),
          );
    if (accepted != true || !mounted) return;
    if (!await AppDevice.setCompatibleRendering(enabled) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('兼容渲染模式未能保存，请重试'))));
    }
  }

  @override
  Widget build(BuildContext context) => SwitchTile(
    title: tr('兼容渲染模式'),
    subtitle: useCineUi(context) && _compatible == null
        ? tr('正在加载…')
        : tr('改用 Skia 渲染（关闭 Impeller），用于换了解码方式仍没有画面的设备'),
    value: _compatible ?? false,
    onChanged: _compatible == null || _switching ? null : _switch,
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => useCineUi(context)
      ? CineNotice(message: text)
      : Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        );
}

class _ProxyDialog extends StatefulWidget {
  const _ProxyDialog({required this.initial});
  final String initial;

  @override
  State<_ProxyDialog> createState() => _ProxyDialogState();
}

class _ProxyDialogState extends State<_ProxyDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    final address = _address.text.trim();
    if (address.isNotEmpty) Navigator.pop(context, address);
  }

  @override
  Widget build(BuildContext context) {
    final cine = useCineUi(context);
    final title = tr('代理地址');
    const hint = 'http://127.0.0.1:7890';
    final support = tr('支持 HTTP、HTTPS、SOCKS5');
    final field = FormTextField(
      controller: _address,
      autofocus: true,
      url: true,
      onSubmitted: (_) => _submit(),
      decoration: cine
          ? cineFieldDecoration(
              context,
              label: title,
              hint: hint,
              icon: Icons.language_rounded,
            )
          : InputDecoration(hintText: hint, helperText: support),
    );
    if (cine) {
      return CineDialogPanel(
        title: title,
        scrollActions: true,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            field,
            Text(support, style: AppDesign.of(context).meta),
          ],
        ),
        actions: [
          CineFilterPill(
            label: tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          CineActionPill(label: tr('保存'), onPressed: _submit),
        ],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: SizedBox(width: 420, child: field),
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
          child: FilledButton(onPressed: _submit, child: Text(tr('保存'))),
        ),
      ],
    );
  }
}
