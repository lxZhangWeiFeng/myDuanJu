import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../../playback_session.dart';
import '../../../source_account.dart';
import '../../player/fade_presence.dart';
import '../../player/player_status.dart';
import '../../settings/source_account_view.dart';
import '../../theme/android_design.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/follow_button.dart';
import '../components/cine_pressable.dart';
import '../components/glass_surface.dart';

const playerPillRadius = BorderRadius.all(Radius.circular(11));
const playerPanelRadius = BorderRadius.all(
  Radius.circular(CineRadius.radiusLG),
);
const playerMuted = Color(0xFFC5CAD5);
const playerOverlayShadows = [Shadow(color: Color(0x88000000), blurRadius: 6)];
const playerStatusStyle = TextStyle(
  color: Colors.white,
  fontSize: 13,
  fontWeight: FontWeight.w600,
  fontFeatures: [FontFeature.tabularFigures()],
);

(Color, GlassTier, GlassStyle, ThemeData)? _darkTheme;

ThemeData androidPlayerTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final seed = theme.colorScheme.primary;
  final design = AndroidDesign.of(context);
  final tier = design.glassTier;
  if (_darkTheme case (
    final color,
    final glass,
    final style,
    final dark,
  ) when color == seed && glass == tier && style == design.glassStyle) {
    return dark;
  }
  final dark = AppTheme.build(
    seed,
    Brightness.dark,
    television: false,
    glassTier: tier,
    glassStyle: design.glassStyle,
  );
  _darkTheme = (seed, tier, design.glassStyle, dark);
  return dark;
}

Future<T?> showAndroidPlayerSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool fitContent = false,
  Color? barrierColor,
}) {
  final screenHeight = MediaQuery.sizeOf(context).height;
  final height = screenHeight * (screenHeight < 500 ? .9 : .6);
  return showGlassBottomSheet<T>(
    context: context,
    builder: builder,
    theme: androidPlayerTheme(context),
    playerStyle: true,
    useRootNavigator: true,
    barrierColor: barrierColor,
    constraints: BoxConstraints(
      minHeight: fitContent ? 0 : height,
      maxHeight: height,
      maxWidth: 640,
    ),
  );
}

class AndroidPlayerGlass extends StatelessWidget {
  const AndroidPlayerGlass({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = playerPanelRadius,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) => GlassSurface(
    playerStyle: true,
    borderRadius: radius,
    padding: padding,
    child: child,
  );
}

class AndroidPlayerTitle extends StatelessWidget {
  const AndroidPlayerTitle({
    super.key,
    required this.title,
    required this.episode,
  });

  final String title;
  final String episode;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 2.0,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 1,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.12,
              shadows: playerOverlayShadows,
            ),
          ),
        ),
        Text(
          episode,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: playerMuted,
            fontSize: 12,
            height: 1.12,
            shadows: playerOverlayShadows,
          ),
        ),
      ],
    ),
  );
}

class AndroidPlayerPauseMark extends StatelessWidget {
  const AndroidPlayerPauseMark({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 54,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Color(0x66000000),
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
      child: Center(
        child: Icon(
          Icons.play_arrow_rounded,
          color: Colors.white,
          size: 28,
          shadows: playerOverlayShadows,
        ),
      ),
    ),
  );
}

class AndroidPlayerAction extends StatelessWidget {
  const AndroidPlayerAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.text,
    this.caption,
    this.selected,
    this.emphasized = false,
    this.glass = true,
    this.compactFace = false,
    this.size = defaultHitSize,
    this.iconSize = 20,
    this.haptic = CineHaptic.light,
    this.focusNode,
  }) : assert(icon != null || text != null),
       assert(size >= defaultHitSize);

  static const defaultHitSize = kMinInteractiveDimension;
  static const compactFaceSize = 34.0;

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final String? text;
  final String? caption;
  final bool? selected;
  final bool emphasized;
  final bool glass;
  final bool compactFace;
  final double size;
  final double iconSize;
  final CineHaptic haptic;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = selected == true;
    final filled = glass && emphasized;
    final color = onPressed == null
        ? playerMuted
        : filled
        ? colors.onPrimaryContainer
        : active || emphasized
        ? colors.primaryFixedDim
        : Colors.white;
    final shadows = glass ? null : playerOverlayShadows;
    final textStyle = playerStatusStyle.copyWith(
      color: color,
      shadows: shadows,
    );
    final radius = compactFace
        ? const BorderRadius.all(Radius.circular(CineRadius.radiusSM))
        : playerPillRadius;
    final faceSize = compactFace ? compactFaceSize : 38.0;
    final caption = this.caption;
    final faceContent = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      spacing: compactFace ? 5 : 6,
      children: [
        if (icon case final icon?)
          Icon(icon, size: iconSize, color: color, shadows: shadows),
        if (text case final text?)
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: compactFace ? textStyle.copyWith(fontSize: 12) : textStyle,
            ),
          ),
      ],
    );
    final content = ConstrainedBox(
      constraints: BoxConstraints(minHeight: faceSize, minWidth: faceSize),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: text == null ? 0 : (compactFace ? 8 : 10),
        ),
        child: caption != null
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  faceContent,
                  Text(
                    caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle.copyWith(fontSize: 10, height: 1.1),
                  ),
                ],
              )
            : faceContent,
      ),
    );
    final face = switch ((glass, compactFace, filled, active)) {
      (false, _, _, _) => content,
      (true, true, _, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          color: const Color(0x66000000),
          border: Border.all(color: const Color(0x24FFFFFF), width: .75),
        ),
        child: content,
      ),
      (true, false, true, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          color: colors.primaryContainer,
        ),
        child: content,
      ),
      (true, false, false, _) => AndroidPlayerGlass(
        radius: radius,
        child: active
            ? DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  color: colors.primaryFixedDim.withValues(alpha: .13),
                  border: Border.all(color: colors.primaryFixedDim),
                ),
                child: content,
              )
            : content,
      ),
    };
    final control = CinePressable(
      minWidth: size,
      minHeight: size,
      onTap: onPressed,
      semanticLabel: label,
      selected: selected,
      focusNode: focusNode,
      haptic: haptic,
      borderRadius: radius,
      child: text != null || caption != null
          ? MediaQuery.withClampedTextScaling(maxScaleFactor: 2.0, child: face)
          : face,
    );
    return text == null || text != label
        ? Tooltip(message: label, excludeFromSemantics: true, child: control)
        : control;
  }
}

class AndroidPlayerRouteAction extends StatelessWidget {
  const AndroidPlayerRouteAction({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => AndroidPlayerAction(
    icon: Icons.swap_horiz_rounded,
    label: tr('线路与换源'),
    glass: false,
    onPressed: onPressed,
  );
}

class AndroidPlayerFollowAction extends StatelessWidget {
  const AndroidPlayerFollowAction({
    super.key,
    required this.store,
    required this.drama,
    this.glass = true,
    this.showCaption = false,
    this.onToggled,
  });

  final LocalStore store;
  final Drama drama;
  final bool glass;
  final bool showCaption;
  final VoidCallback? onToggled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      store.followListenable,
      store.sessionListenable,
      store.sourceListenable,
    ]),
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      return AndroidPlayerAction(
        key: const ValueKey('follow-toggle'),
        icon: followed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
        label: followed ? tr('已追剧，轻点取消') : tr('追剧'),
        caption: showCaption ? (followed ? tr('已追') : tr('追剧')) : null,
        selected: followed,
        glass: glass,
        haptic: CineHaptic.none,
        onPressed: () {
          toggleFollow(context, store, drama);
          onToggled?.call();
        },
      );
    },
  );
}

class AndroidPlayerBatchBar extends StatelessWidget {
  const AndroidPlayerBatchBar({
    super.key,
    required this.count,
    required this.all,
    required this.onCancel,
    required this.onToggleAll,
    required this.onDownload,
  });

  final int count;
  final bool all;
  final VoidCallback onCancel;
  final VoidCallback onToggleAll;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) => AndroidPlayerGlass(
    padding: const EdgeInsets.all(8),
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      spacing: 4,
      runSpacing: 4,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(tr('已选 {0} 集', [count]), style: playerStatusStyle),
        ),
        AndroidPlayerAction(
          label: tr('取消'),
          text: tr('取消'),
          glass: false,
          onPressed: onCancel,
        ),
        AndroidPlayerAction(
          label: all ? tr('取消全选') : tr('全选'),
          text: all ? tr('取消全选') : tr('全选'),
          glass: false,
          haptic: CineHaptic.selection,
          onPressed: onToggleAll,
        ),
        AndroidPlayerAction(
          icon: Icons.download_rounded,
          label: tr('下载'),
          text: tr('下载'),
          emphasized: onDownload != null,
          onPressed: onDownload,
        ),
      ],
    ),
  );
}

class AndroidPlayerHeader extends StatelessWidget {
  const AndroidPlayerHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.onClose,
    this.actions = const [],
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onClose;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        spacing: 4,
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AndroidDesign.of(
                      context,
                    ).sectionTitle.copyWith(color: Colors.white),
                  ),
                ),
                if (subtitle case final subtitle?)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: playerStatusStyle.copyWith(color: playerMuted),
                  ),
              ],
            ),
          ),
          ...actions,
          if (onClose case final onClose?)
            AndroidPlayerAction(
              icon: Icons.close_rounded,
              label: tr('关闭'),
              onPressed: onClose,
              glass: false,
            ),
        ],
      ),
    ),
  );
}

class AndroidPlayerChoices<T> extends StatelessWidget {
  const AndroidPlayerChoices({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => ListView.separated(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
    itemCount: values.length,
    separatorBuilder: (_, _) => const SizedBox(height: 4),
    itemBuilder: (context, index) {
      final value = values[index];
      final title = label(value);
      return AndroidPlayerAction(
        label: title,
        text: title,
        selected: value == selected,
        glass: value == selected,
        haptic: CineHaptic.selection,
        onPressed: () => onSelected(value),
      );
    },
  );
}

class AndroidPlayerTransportDock extends StatelessWidget {
  const AndroidPlayerTransportDock({
    super.key,
    required this.progress,
    required this.leading,
    required this.trailing,
    this.pinned,
  });

  final Widget progress;
  final List<Widget> leading;
  final List<Widget> trailing;
  final Widget? pinned;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: progress,
      ),
      Row(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: box.maxWidth),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: leading),
                      Row(mainAxisSize: MainAxisSize.min, children: trailing),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?pinned,
        ],
      ),
    ],
  );
}

class AndroidPlayerDrawer extends StatelessWidget {
  const AndroidPlayerDrawer({
    super.key,
    required this.child,
    required this.onClose,
    this.width = 360,
  });

  final Widget? child;
  final VoidCallback onClose;
  final double width;

  @override
  Widget build(BuildContext context) {
    final content = child;
    return Stack(
      fit: StackFit.expand,
      children: [
        FadePresence(
          child: content == null
              ? null
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClose,
                  excludeFromSemantics: true,
                  child: const ColoredBox(color: Color(0x80000000)),
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: width,
                height: double.infinity,
                child: FadePresence(
                  duration: Motion.long,
                  slideFrom: const Offset(1, 0),
                  child: content == null
                      ? null
                      : BlockSemantics(
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            child: AndroidPlayerGlass(child: content),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class AndroidPlayerHud extends StatelessWidget {
  const AndroidPlayerHud({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: AndroidPlayerGlass(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      radius: const BorderRadius.all(Radius.circular(CineRadius.radiusMD)),
      child: DefaultTextStyle.merge(
        style: playerStatusStyle,
        textAlign: TextAlign.center,
        child: child,
      ),
    ),
  );
}

class AndroidPlayerShade extends StatelessWidget {
  const AndroidPlayerShade({super.key, this.top = false});

  final bool top;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: top ? Alignment.bottomCenter : Alignment.topCenter,
            end: top ? Alignment.topCenter : Alignment.bottomCenter,
            stops: top ? const [0, .45, .82] : const [0, .4, .72],
            colors: [Colors.transparent, design.scrimTop, design.scrimBottom],
          ),
        ),
      ),
    );
  }
}

class AndroidPlayerSaveWarning extends StatelessWidget {
  const AndroidPlayerSaveWarning({
    super.key,
    required this.message,
    required this.retry,
  });

  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => AndroidPlayerGlass(
    padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
    child: Row(
      spacing: 8,
      children: [
        Icon(
          Icons.warning_amber_rounded,
          color: Theme.of(context).colorScheme.error,
        ),
        Expanded(child: Text(message, style: playerStatusStyle)),
        AndroidPlayerAction(
          label: tr('重试保存'),
          text: tr('重试保存'),
          glass: false,
          onPressed: retry,
        ),
      ],
    ),
  );
}

class AndroidPlayerLoading extends StatelessWidget {
  const AndroidPlayerLoading({
    super.key,
    required this.session,
    this.title,
    this.buffering = false,
    this.placeholder = false,
  });

  final PlaybackSession session;
  final String? title;
  final bool buffering;
  final bool placeholder;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ColoredBox(
      color: buffering ? Colors.transparent : const Color(0xFF090B10),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: AndroidPlayerGlass(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                if (!placeholder)
                  const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                if (title case final title?)
                  Text(
                    title,
                    style: playerStatusStyle,
                    textAlign: TextAlign.center,
                  ),
                if (!placeholder)
                  Text(
                    buffering ? tr('正在缓冲') : session.loadingMessage,
                    style: playerStatusStyle.copyWith(color: playerMuted),
                    textAlign: TextAlign.center,
                  ),
                if (!placeholder && !session.local)
                  NetworkSpeedText(session: session, style: playerStatusStyle),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class AndroidPlayerFailure extends StatelessWidget {
  const AndroidPlayerFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });

  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final login =
        session.loginRequired &&
        sourceAccountAvailable(session.detail.drama.source);
    final retry = login
        ? tr('去登录')
        : session.localFailure
        ? tr('重试本地播放')
        : tr('重试');
    return ColoredBox(
      color: const Color(0xE6090B10),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AndroidPlayerGlass(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(
                    Icons.play_disabled_rounded,
                    size: 28,
                    color: colors.primary,
                  ),
                  Semantics(
                    header: true,
                    child: Text(
                      tr('暂时无法播放'),
                      style: AndroidDesign.of(
                        context,
                      ).sectionTitle.copyWith(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  Text(
                    error,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: playerMuted,
                      fontSize: 14,
                      height: 1.4,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.center,
                    children: [
                      AndroidPlayerAction(
                        label: retry,
                        text: retry,
                        emphasized: true,
                        focusNode: retryFocus,
                        onPressed: () async {
                          if (!login ||
                              await showSourceAccountLogin(
                                    context,
                                    source: session.detail.drama.source,
                                    playerTheme: androidPlayerTheme(context),
                                  ) !=
                                  null) {
                            await session.retry();
                          }
                        },
                      ),
                      if (!session.loginRequired && session.currentPosition > 0)
                        AndroidPlayerAction(
                          label: tr('从头播放'),
                          text: tr('从头播放'),
                          glass: false,
                          onPressed: session.retryFromStart,
                        ),
                      if (session.localFailure)
                        AndroidPlayerAction(
                          label: tr('改为在线播放'),
                          text: tr('改为在线播放'),
                          glass: false,
                          onPressed: session.switchOnline,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
