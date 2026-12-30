import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../background_playback.dart';
import '../../cast_session.dart';
import '../../local_store.dart';
import '../../playback_session.dart';
import '../android/shell/android_docked_bar.dart';
import '../shell/shell_metrics.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'playback_page.dart';
import 'player_surface.dart';

class DockedPlaybackBar extends StatelessWidget {
  const DockedPlaybackBar({
    super.key,
    required this.store,
    this.bottomInset = false,
    this.inAndroidShell = false,
    this.androidTierOverride,
  });

  final LocalStore store;
  final bool bottomInset;
  final bool inAndroidShell;
  final GlassTier? androidTierOverride;

  void _restore(BuildContext context, BackgroundPlaybackController background) {
    final handle = background.take();
    if (handle == null) return;
    unawaited(
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaybackPage(store: store, handle: handle),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.television) {
      return const SizedBox.shrink();
    }
    final cineMobile = isCineMobileUi(context) || inAndroidShell;
    if (cineMobile &&
        !inAndroidShell &&
        ShellMetrics.maybeOf(context) != null) {
      return const SizedBox.shrink();
    }
    final scope = AppScope.of(context);
    final background = scope.backgroundPlayback;
    final cast = scope.castSession;
    if (background == null && cast == null) return const SizedBox.shrink();
    void close() {
      unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
      background?.stop();
    }

    void closeCast() {
      unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
      if (cast != null) unawaited(cast.stop());
    }

    void restoreCast() {
      if (cast?.showMiniBar == true) {
        unawaited(showCastSessionPage(context, cast!));
      }
    }

    return ListenableBuilder(
      listenable: Listenable.merge([?background, ?cast]),
      builder: (context, _) {
        final session = background?.session;
        final casting = cast?.showMiniBar == true;
        if (cineMobile) {
          final bar = casting
              ? AndroidDockedBar(
                  key: ValueKey('cast-${cast!.detail.drama.id}'),
                  castSession: cast,
                  bottomInset: bottomInset,
                  inShell: inAndroidShell,
                  tierOverride: androidTierOverride,
                  onRestore: restoreCast,
                  onClose: closeCast,
                )
              : session == null || !session.usable
              ? const SizedBox.shrink()
              : AndroidDockedBar(
                  key: ValueKey(session.detail.drama.id),
                  session: session,
                  bottomInset: bottomInset,
                  inShell: inAndroidShell,
                  tierOverride: androidTierOverride,
                  onRestore: () => _restore(context, background!),
                  onClose: close,
                );
          return inAndroidShell
              ? bar
              : AnimatedSize(
                  duration: Motion.of(context, Motion.medium),
                  curve: Motion.standard,
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.none,
                  child: bar,
                );
        }
        return AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          alignment: Alignment.topCenter,
          child: casting
              ? _CastBarContent(
                  key: ValueKey('cast-${cast!.detail.drama.id}'),
                  controller: cast,
                  bottomInset: bottomInset,
                  onRestore: restoreCast,
                  onClose: closeCast,
                )
              : session == null || !session.usable
              ? const SizedBox.shrink()
              : _BarContent(
                  key: ValueKey(session.detail.drama.id),
                  session: session,
                  bottomInset: bottomInset,
                  onRestore: () => _restore(context, background!),
                  onClose: close,
                ),
        );
      },
    );
  }
}

class _CastBarContent extends StatelessWidget {
  const _CastBarContent({
    super.key,
    required this.controller,
    required this.bottomInset,
    required this.onRestore,
    required this.onClose,
  });
  final CastSessionController controller;
  final bool bottomInset;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    if (!controller.showMiniBar) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final failed = controller.error != null || !controller.started;
    final playing = controller.state == 'playing';
    final drama = controller.detail.drama;
    final subtitle =
        '${controller.device.name} · ${controller.currentEpisode.label} · ${castPlaybackLabel(controller)}';
    final button = IconButton.styleFrom(
      fixedSize: const Size.square(kMinInteractiveDimension),
      minimumSize: const Size.square(kMinInteractiveDimension),
      tapTargetSize: MaterialTapTargetSize.padded,
      padding: EdgeInsets.zero,
    );
    return Dismissible(
      key: ValueKey('cast-dismiss-${drama.id}'),
      direction: DismissDirection.horizontal,
      resizeDuration: null,
      onDismissed: (_) => onClose(),
      background: ColoredBox(
        color: colors.errorContainer,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Icon(Icons.close_rounded, color: colors.onErrorContainer),
          ),
        ),
      ),
      secondaryBackground: ColoredBox(
        color: colors.errorContainer,
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Icon(Icons.close_rounded, color: colors.onErrorContainer),
          ),
        ),
      ),
      child: GestureDetector(
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -240) onRestore();
        },
        child: Material(
          color: colors.surfaceContainerHigh,
          child: AnimatedPadding(
            duration: Motion.of(context, Motion.medium),
            curve: Motion.standard,
            padding: EdgeInsets.only(
              bottom: bottomInset ? MediaQuery.paddingOf(context).bottom : 0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  onTap: onRestore,
                  child: SizedBox(
                    height:
                        (MediaQuery.textScalerOf(context).scale(14) * 3 + 12)
                            .clamp(60.0, double.infinity),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 34,
                            height: 46,
                            child: DramaCover(
                              adaptiveDecode: true,
                              drama: drama,
                              radius: CineRadius.radiusXS,
                              details: false,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 2,
                              children: [
                                Row(
                                  spacing: 4,
                                  children: [
                                    Icon(
                                      Icons.cast_connected_rounded,
                                      size: 16,
                                      color: colors.primary,
                                    ),
                                    Expanded(
                                      child: Text(
                                        drama.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: text.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodySmall?.copyWith(
                                    color: controller.error == null
                                        ? colors.onSurfaceVariant
                                        : colors.error,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            style: button,
                            tooltip: failed
                                ? tr('重试')
                                : playing
                                ? tr('暂停')
                                : tr('播放'),
                            onPressed: controller.busy || controller.leaving
                                ? null
                                : () {
                                    if (failed) {
                                      unawaited(controller.retry());
                                    } else {
                                      unawaited(controller.togglePlaying());
                                    }
                                  },
                            icon: controller.busy
                                ? const SizedBox.square(
                                    dimension: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                    ),
                                  )
                                : Icon(
                                    failed
                                        ? Icons.refresh_rounded
                                        : playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                          ),
                          if (controller.hasNext)
                            IconButton(
                              style: button,
                              tooltip: tr('下一集'),
                              onPressed: controller.busy
                                  ? null
                                  : () => unawaited(
                                      controller.playEpisode(
                                        controller.index + 1,
                                      ),
                                    ),
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          IconButton(
                            style: button,
                            tooltip: tr('结束投屏'),
                            onPressed: onClose,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                LinearProgressIndicator(
                  value: controller.duration > 0
                      ? (controller.position / controller.duration).clamp(
                          0.0,
                          1.0,
                        )
                      : 0,
                  minHeight: 2.5,
                  backgroundColor: colors.outlineVariant.withValues(alpha: .35),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BarContent extends StatelessWidget {
  const _BarContent({
    super.key,
    required this.session,
    required this.bottomInset,
    required this.onRestore,
    required this.onClose,
  });

  final PlaybackSession session;
  final bool bottomInset;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  void _selectionClick() {
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
  }

  Widget _loadingPauseIcon(Color color) => SizedBox.square(
    key: const ValueKey('loading-pause'),
    dimension: 26,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: CircularProgressIndicator(strokeWidth: 1.5, color: color),
        ),
        const Icon(Icons.pause_rounded, size: CineIconSize.sm),
      ],
    ),
  );

  String _subtitle() {
    final episode = session.episode.label;
    if (session.error != null) return tr('播放失败');
    if (session.loading) return tr('正在加载 · {0}', [episode]);
    if (session.paused) return tr('已暂停 · {0}', [episode]);
    return episode;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final drama = session.detail.drama;
    final safeBottom = bottomInset ? MediaQuery.paddingOf(context).bottom : 0.0;
    final compactButton = IconButton.styleFrom(
      fixedSize: const Size.square(kMinInteractiveDimension),
      minimumSize: const Size.square(kMinInteractiveDimension),
      tapTargetSize: MaterialTapTargetSize.padded,
      padding: EdgeInsets.zero,
    );
    return Dismissible(
      key: ValueKey('docked-dismiss-${drama.id}'),
      direction: DismissDirection.horizontal,
      onDismissed: (_) => onClose(),
      background: ColoredBox(
        color: colors.errorContainer.withValues(alpha: 0.7),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 20),
            child: Icon(Icons.close_rounded, color: colors.onErrorContainer),
          ),
        ),
      ),
      secondaryBackground: ColoredBox(
        color: colors.errorContainer.withValues(alpha: 0.7),
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 20),
            child: Icon(Icons.close_rounded, color: colors.onErrorContainer),
          ),
        ),
      ),
      child: GestureDetector(
        onVerticalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) < -240) {
            _selectionClick();
            onRestore();
          }
        },
        child: Material(
          color: colors.surfaceContainerHigh,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: colors.outlineVariant.withValues(alpha: 0.45),
                  width: 0.5,
                ),
              ),
            ),
            child: AnimatedPadding(
              duration: Motion.of(context, Motion.medium),
              curve: Motion.standard,
              padding: EdgeInsets.only(bottom: safeBottom),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ProgressStripe(session: session),
                  InkWell(
                    onTap: onRestore,
                    child: SizedBox(
                      height:
                          (MediaQuery.textScalerOf(context).scale(14) * 3 + 12)
                              .clamp(60.0, double.infinity),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 34,
                              height: 46,
                              child: DramaCover(
                                adaptiveDecode: true,
                                drama: drama,
                                radius: CineRadius.radiusXS,
                                details: false,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 2,
                                children: [
                                  Text(
                                    drama.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    _subtitle(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodySmall?.copyWith(
                                      color: session.error != null
                                          ? colors.error
                                          : colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            StreamBuilder<bool>(
                              stream: session.player.stream.playing,
                              initialData: session.player.state.playing,
                              builder: (context, snapshot) {
                                final active =
                                    !session.paused &&
                                    (session.loading ||
                                        (snapshot.data ??
                                            session.player.state.playing));
                                final failed = session.error != null;
                                final loading =
                                    session.loading && !failed && active;
                                final icon = failed
                                    ? Icons.refresh_rounded
                                    : active
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded;
                                return IconButton(
                                  style: compactButton,
                                  tooltip: failed
                                      ? tr('重试')
                                      : active
                                      ? tr('暂停')
                                      : tr('播放'),
                                  onPressed: () {
                                    _selectionClick();
                                    if (session.error != null) {
                                      unawaited(session.retry());
                                    } else if (active) {
                                      session.pause();
                                    } else {
                                      session.setPlaying(true);
                                    }
                                  },
                                  icon: ToggleIconSwitcher(
                                    child: loading
                                        ? _loadingPauseIcon(colors.primary)
                                        : Icon(icon, key: ValueKey(icon)),
                                  ),
                                );
                              },
                            ),
                            if (session.hasNext)
                              IconButton(
                                style: compactButton,
                                tooltip: tr('下一集'),
                                onPressed: () {
                                  _selectionClick();
                                  unawaited(session.next());
                                },
                                icon: const Icon(Icons.skip_next_rounded),
                              ),
                            IconButton(
                              style: compactButton,
                              tooltip: tr('停止播放'),
                              onPressed: onClose,
                              icon: const Icon(
                                Icons.close_rounded,
                                size: CineIconSize.regular,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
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

class _ProgressStripe extends StatelessWidget {
  const _ProgressStripe({required this.session});

  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return RepaintBoundary(
      child: SizedBox(
        height: 2,
        child: PlaybackProgressBuilder(
          player: session.player,
          listenBuffer: false,
          minInterval: const Duration(seconds: 1),
          builder: (context) {
            final state = session.player.state;
            final duration = state.duration.inMilliseconds;
            final value = duration > 0
                ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
                : 0.0;
            return LinearProgressIndicator(
              value: value,
              minHeight: 2,
              backgroundColor: colors.outlineVariant.withValues(alpha: 0.35),
              valueColor: AlwaysStoppedAnimation(colors.primary),
            );
          },
        ),
      ),
    );
  }
}
