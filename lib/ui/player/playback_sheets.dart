import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../components/cine_pressable.dart';
import '../theme/app_design.dart';
import '../theme/app_theme.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';
import 'playback_enhancement_settings.dart';
import 'player_chrome.dart';
import 'source_switch_drawer.dart';

(Color, ThemeData)? _darkPlayerTheme;

ThemeData playerTheme(BuildContext context) {
  if (AppScope.formFactorOf(context) != FormFactor.television) {
    return playerDarkTheme(context);
  }
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final seed = theme.colorScheme.primary;
  if (_darkPlayerTheme case (final cached, final dark) when cached == seed) {
    return dark;
  }
  final dark = AppTheme.build(seed, Brightness.dark, television: false);
  _darkPlayerTheme = (seed, dark);
  return dark;
}

Future<void> showPlayerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool dark = true,
  bool fitContent = false,
  Color? barrierColor,
}) {
  if (AppScope.formFactorOf(context) != FormFactor.television) {
    return showPlayerGlassSheet<void>(
      dark: dark,
      context: context,
      builder: builder,
      fitContent: fitContent,
      barrierColor: barrierColor,
    );
  }
  final theme = dark ? playerTheme(context) : Theme.of(context);
  final height = MediaQuery.sizeOf(context).height * .6;
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    barrierColor: barrierColor,
    backgroundColor: theme.colorScheme.surfaceContainerLow,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(CineRadius.radiusXL),
      ),
    ),
    clipBehavior: Clip.antiAlias,
    constraints: fitContent
        ? BoxConstraints(maxHeight: height)
        : BoxConstraints.tightFor(height: height),
    builder: (context) => Theme(
      data: theme,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: theme.colorScheme.onSurface),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: .45,
                  ),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: Builder(builder: builder)),
          ],
        ),
      ),
    ),
  );
}

Future<void> showPlaybackRoutes(
  BuildContext context,
  PlaybackSession session,
) => showPlayerSheet(
  context,
  (_) => PlayerRemoteShortcuts(
    child: SourceSwitchDrawer(
      store: session.store,
      drama: session.detail.drama,
      session: session,
    ),
  ),
);

class PlayerRemoteShortcuts extends StatelessWidget {
  const PlayerRemoteShortcuts({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
    },
    child: FocusTraversalGroup(child: child),
  );
}

Future<void> showDetailRoutes(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  required ValueChanged<Drama> onDrama,
  VoidCallback? onStart,
}) => showPlayerSheet(
  context,
  (_) => SourceSwitchDrawer(
    store: store,
    drama: drama,
    onStart: onStart,
    onDrama: onDrama,
  ),
  dark: false,
);

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(spacing: 8, children: children),
    ),
  );
}

class PlaybackSettings extends StatelessWidget {
  const PlaybackSettings({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (AppScope.formFactorOf(context) != FormFactor.television)
        PlayerHeader(title: tr('播放设置'), onClose: () => Navigator.pop(context))
      else
        SheetHeader(
          children: [
            Expanded(
              child: Text(tr('播放设置'), style: AppDesign.of(context).pageTitle),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
              tooltip: tr('关闭'),
            ),
          ],
        ),
      Expanded(
        child: PlaybackSettingsList(
          session: session,
          onFailure: onFailure,
          onMiniWindow: onMiniWindow,
          onCast: () {
            final navigator = Navigator.of(context);
            navigator.pop();
            unawaited(startCast(navigator.context, session));
          },
        ),
      ),
    ],
  );
}

class PlaybackSettingsList extends StatelessWidget {
  const PlaybackSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
    required this.onCast,
    this.onRoutes,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;
  final VoidCallback onCast;
  final VoidCallback? onRoutes;

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final label = AppDesign.of(
        context,
      ).body.copyWith(color: colors.onSurfaceVariant);
      final bottom = MediaQuery.paddingOf(context).bottom;
      final television =
          AppScope.formFactorOf(context) == FormFactor.television;
      final sections = [
        (
          title: tr('倍速'),
          choices: [
            for (final speed in playbackSpeeds)
              _Choice(
                label: '${speed}x',
                selected: speed == session.speed,
                onSelected: () => _change(() => session.setSpeed(speed)),
              ),
          ],
        ),
        (
          title: tr('清晰度'),
          choices: session.local
              ? [
                  _Choice(
                    label: session.qualityLabel,
                    selected: true,
                    onSelected: null,
                  ),
                ]
              : [
                  for (final quality in [...session.qualities, 0])
                    _Choice(
                      label: quality == 0
                          ? (session.quality == 0
                                ? session.qualityLabel
                                : tr('自动'))
                          : '${quality}P',
                      selected: quality == session.quality,
                      onSelected: session.ready
                          ? () => _change(() => session.setQuality(quality))
                          : null,
                    ),
                ],
        ),
        if (!session.audio)
          (
            title: tr('画面比例'),
            choices: [
              for (final fit in VideoFit.values)
                _Choice(
                  label: fit.label,
                  selected: fit == session.videoFit,
                  onSelected: () => _change(() => session.setVideoFit(fit)),
                ),
            ],
          ),
        (
          title: sleepTimerLabel(session),
          choices: [
            for (final choice in sleepChoices)
              _Choice(
                label: choice.label,
                selected: choice.selected(session),
                onSelected: () => choice.apply(session),
              ),
          ],
        ),
      ];
      final danmaku = <Widget>[
        if (session.danmakuSupported) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('弹幕')),
            value: session.danmakuEnabled,
            onChanged: (_) => _change(session.toggleDanmaku),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 8),
            shape: const Border(),
            collapsedShape: const Border(),
            leading: const Icon(Icons.text_fields_rounded),
            title: Text(tr('弹幕样式')),
            subtitle: Text(
              tr('字号、颜色、透明度、合并与显示区域'),
              style: AppDesign.of(context).meta.copyWith(color: label.color),
            ),
            children: [
              DanmakuSettings(
                session: session,
                onFailure: onFailure,
                dense: true,
              ),
            ],
          ),
        ],
      ];
      final tools = <Widget>[
        if (MediaControls.backgroundToggleSupported)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('后台播放')),
            subtitle: Text(
              Platform.isAndroid || Platform.isIOS
                  ? tr('离开应用或锁屏后继续播放')
                  : tr('最小化后继续播放'),
              style: AppDesign.of(context).meta.copyWith(color: label.color),
            ),
            value: session.backgroundPlayback,
            onChanged: (value) =>
                _change(() => session.setBackgroundPlayback(value)),
          ),
        if (!television)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('退出播放页后继续播放')),
            subtitle: Text(
              tr('播放中返回主界面时继续播放'),
              style: AppDesign.of(context).meta.copyWith(color: label.color),
            ),
            value: session.keepPlayingOnExit,
            onChanged: (value) =>
                _change(() => session.setKeepPlayingOnExit(value)),
          ),
      ];
      final output = <Widget>[
        if (onMiniWindow case final onMiniWindow?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.picture_in_picture_alt_rounded),
            title: Text(tr('小窗播放')),
            onTap: onMiniWindow,
          ),
        if (castSupported)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cast_rounded),
            title: Text(tr('投屏')),
            onTap: onCast,
          ),
      ];
      final routesTile = ListTile(
        leading: const Icon(Icons.swap_horiz_rounded),
        title: Text(tr('线路与换源')),
        onTap: onRoutes ?? () => showPlaybackRoutes(context, session),
      );
      Widget options(List<Widget> choices) =>
          Wrap(spacing: 8, runSpacing: 8, children: choices);
      return ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + bottom),
        children: [
          if (television)
            routesTile
          else
            _SettingsGroup(children: [routesTile]),
          PlaybackEnhancementSettings(session: session, onFailure: onFailure),
          if (!television) ...[
            for (final section in sections)
              _SettingsGroup(
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      section.title,
                      style: AppDesign.of(context).sectionTitle,
                    ),
                  ),
                  const SizedBox(height: 8),
                  options(section.choices),
                ],
              ),
            for (final rows in [danmaku, tools, output])
              if (rows.isNotEmpty) _SettingsGroup(children: rows),
          ] else ...[
            for (final (index, section) in sections.indexed) ...[
              if (index > 0) const SizedBox(height: 18),
              Text(section.title, style: label),
              const SizedBox(height: 10),
              options(section.choices),
            ],
            if (danmaku.isNotEmpty || tools.isNotEmpty)
              const SizedBox(height: 8),
            ...danmaku,
            ...tools,
            ...output,
          ],
        ],
      );
    },
  );
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: PlayerGlass(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: ListTileTheme(
        data: const ListTileThemeData(minTileHeight: 48),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
  );
}

typedef SleepChoice = ({
  String label,
  bool Function(PlaybackSession) selected,
  void Function(PlaybackSession) apply,
});

final List<SleepChoice> sleepChoices = [
  (
    label: tr('关闭'),
    selected: (session) =>
        session.sleepMinutes == 0 && !session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(),
  ),
  (
    label: tr('播完本集'),
    selected: (session) => session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(episodeEnd: true),
  ),
  for (final minutes in const [15, 30, 60, 90])
    (
      label: tr('{0} 分钟', [minutes]),
      selected: (session) => session.sleepMinutes == minutes,
      apply: (session) => session.setSleepTimer(minutes: minutes),
    ),
];

String sleepTimerLabel(PlaybackSession session) {
  if (session.sleepAtEpisodeEnd) return tr('定时停止 · 本集播完后暂停');
  final at = session.sleepAt;
  if (at == null) return tr('定时停止');
  final time =
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  return tr('定时停止 · {0} 暂停', [time]);
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onSelected,
  });
  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) =>
      AppScope.formFactorOf(context) != FormFactor.television
      ? PlayerAction(
          label: label,
          text: label,
          selected: selected,
          haptic: CineHaptic.selection,
          onPressed: onSelected,
        )
      : ChoiceChip(
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          shape: const StadiumBorder(),
          onSelected: onSelected == null
              ? null
              : (_) {
                  unawaited(
                    HapticFeedback.selectionClick().catchError((Object _) {}),
                  );
                  onSelected!();
                },
        );
}
