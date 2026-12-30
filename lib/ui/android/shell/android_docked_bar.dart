import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app_language.dart';
import '../../../cast_session.dart';
import '../../../models.dart';
import '../../../playback_session.dart';
import '../../player/cast_page.dart';
import '../../player/player_surface.dart';
import '../../theme/app_design.dart';
import '../../theme/motion.dart';
import '../../widgets/cover_image.dart';
import '../../widgets/motion/motion_widgets.dart';
import '../../components/cine_pressable.dart';
import '../../components/glass_surface.dart';

const _radius = BorderRadius.all(Radius.circular(15));
const _actionRadius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));

class AndroidDockedBar extends StatefulWidget {
  const AndroidDockedBar({
    super.key,
    this.session,
    this.castSession,
    required this.bottomInset,
    required this.inShell,
    required this.onRestore,
    required this.onClose,
    this.tierOverride,
  }) : assert((session == null) != (castSession == null));

  final PlaybackSession? session;
  final CastSessionController? castSession;
  final bool bottomInset;
  final bool inShell;
  final VoidCallback onRestore;
  final VoidCallback onClose;
  final GlassTier? tierOverride;

  @override
  State<AndroidDockedBar> createState() => _AndroidDockedBarState();
}

class _AndroidDockedBarState extends State<AndroidDockedBar> {
  double _verticalTravel = 0;

  void _verticalDragEnd(DragEndDetails details) {
    if (_verticalTravel > -32 && (details.primaryVelocity ?? 0) >= -240) return;
    unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    widget.onRestore();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([?widget.session, ?widget.castSession]),
    builder: (context, _) => _bar(context),
  );

  Widget _bar(BuildContext context) {
    final session = widget.session;
    final cast = widget.castSession;
    if (cast != null && !cast.showMiniBar) return const SizedBox.shrink();
    if (session != null && !session.usable) return const SizedBox.shrink();
    final drama = cast?.detail.drama ?? session!.detail.drama;
    final failed = cast != null ? cast.error != null : session!.error != null;
    final subtitle = cast != null
        ? '${cast.device.name} · ${cast.currentEpisode.label} · ${castPlaybackLabel(cast)}'
        : _localSubtitle(session!);
    final bottom = widget.inShell
        ? 0.0
        : widget.bottomInset
        ? CineDockSizes.bottomGap + MediaQuery.paddingOf(context).bottom
        : CineDockSizes.betweenGap;
    final pad = isCinePadLayout(context);
    final inset = cinePageInset(context);
    final offstage = ModalRoute.isCurrentOf(context) == false;
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, 0, inset, bottom),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: pad ? AppLayoutWidth.dialog : double.infinity,
            ),
            child: Dismissible(
              key: ValueKey(
                '${cast == null ? 'docked' : 'cast'}-dismiss-${drama.id}',
              ),
              direction: DismissDirection.horizontal,
              movementDuration: Motion.of(context, Motion.short),
              resizeDuration: null,
              onDismissed: (_) => widget.onClose(),
              background: const _DismissFeedback(
                alignment: Alignment.centerLeft,
              ),
              secondaryBackground: const _DismissFeedback(
                alignment: Alignment.centerRight,
              ),
              child: GestureDetector(
                onVerticalDragStart: (_) => _verticalTravel = 0,
                onVerticalDragUpdate: (details) =>
                    _verticalTravel += details.delta.dy,
                onVerticalDragEnd: _verticalDragEnd,
                child: SizedBox(
                  height: CineDockSizes.playerHeightOf(context),
                  width: double.infinity,
                  child: GlassSurface(
                    borderRadius: _radius,
                    tierOverride: offstage
                        ? GlassTier.tintedGlass
                        : widget.tierOverride,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            6,
                            0,
                            4,
                            0,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: _RestoreArea(
                                  drama: drama,
                                  subtitle: subtitle,
                                  failed: failed,
                                  casting: cast != null,
                                  onTap: widget.onRestore,
                                ),
                              ),
                              if (cast != null) ...[
                                _CastPlayPauseAction(controller: cast),
                                if (cast.hasNext)
                                  _DockAction(
                                    label: tr('下一集'),
                                    onTap: cast.busy
                                        ? null
                                        : () => unawaited(
                                            cast.playEpisode(cast.index + 1),
                                          ),
                                    child: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 22,
                                    ),
                                  ),
                              ] else ...[
                                _PlayPauseAction(session: session!),
                                if (session.hasNext)
                                  _DockAction(
                                    label: tr('下一集'),
                                    onTap: () => unawaited(session.next()),
                                    child: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 22,
                                    ),
                                  ),
                              ],
                              _DockAction(
                                label: cast == null ? tr('停止播放') : tr('结束投屏'),
                                onTap: widget.onClose,
                                haptic: CineHaptic.none,
                                child: const Icon(
                                  Icons.close_rounded,
                                  size: CineIconSize.regular,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 2.5,
                          child: IgnorePointer(
                            child: cast == null
                                ? _ProgressLight(session: session!)
                                : _ProgressTrack(
                                    progress: cast.duration > 0
                                        ? (cast.position / cast.duration).clamp(
                                            0.0,
                                            1.0,
                                          )
                                        : 0,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _localSubtitle(PlaybackSession session) {
    final episode = session.episode.label;
    if (session.error != null) return tr('播放失败 · {0}', [episode]);
    if (session.loading) return tr('正在加载 · {0}', [episode]);
    if (session.paused) return tr('已暂停 · {0}', [episode]);
    return episode;
  }
}

class _RestoreArea extends StatelessWidget {
  const _RestoreArea({
    required this.drama,
    required this.subtitle,
    required this.failed,
    required this.casting,
    required this.onTap,
  });
  final Drama drama;
  final String subtitle;
  final bool failed;
  final bool casting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return CinePressable(
      onTap: onTap,
      expand: true,
      haptic: CineHaptic.selection,
      borderRadius: _actionRadius,
      semanticLabel: casting
          ? tr('返回投屏：{0} · {1}', [drama.title, subtitle])
          : tr('返回播放：{0} · {1}', [drama.title, subtitle]),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: CineSpace.spaceXS,
          children: [
            if (constraints.maxWidth >= 86)
              SizedBox(
                width: 32,
                height: 42,
                child: IgnorePointer(
                  child: DramaCover(
                    drama: drama,
                    details: false,
                    radius: CineRadius.radiusXS,
                    adaptiveDecode: true,
                  ),
                ),
              ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Row(
                      spacing: 4,
                      children: [
                        if (casting)
                          Icon(
                            Icons.cast_connected_rounded,
                            size: 14,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        Expanded(
                          child: Text(
                            drama.title,
                            style: design.cardTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: Text(
                      subtitle,
                      style: design.meta.copyWith(
                        color: failed ? design.danger : design.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CastPlayPauseAction extends StatelessWidget {
  const _CastPlayPauseAction({required this.controller});
  final CastSessionController controller;

  @override
  Widget build(BuildContext context) {
    final failed = controller.error != null || !controller.started;
    final playing = controller.state == 'playing';
    final icon = failed
        ? Icons.refresh_rounded
        : playing
        ? Icons.pause_rounded
        : Icons.play_arrow_rounded;
    return _DockAction(
      label: failed
          ? tr('重试')
          : playing
          ? tr('暂停')
          : tr('播放'),
      onTap: controller.busy || controller.leaving
          ? null
          : () {
              if (failed) {
                unawaited(controller.retry());
              } else {
                unawaited(controller.togglePlaying());
              }
            },
      child: controller.busy
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 1.5),
            )
          : ToggleIconSwitcher(
              child: Icon(icon, key: ValueKey(icon), size: CineIconSize.lg),
            ),
    );
  }
}

class _PlayPauseAction extends StatelessWidget {
  const _PlayPauseAction({required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    stream: session.player.stream.playing,
    initialData: session.player.state.playing,
    builder: (context, snapshot) {
      final failed = session.error != null;
      final active =
          !session.paused &&
          (session.loading || (snapshot.data ?? session.player.state.playing));
      final loading = session.loading && !failed && active;
      final icon = failed
          ? Icons.refresh_rounded
          : active
          ? Icons.pause_rounded
          : Icons.play_arrow_rounded;
      return _DockAction(
        label: failed
            ? tr('重试')
            : active
            ? tr('暂停')
            : tr('播放'),
        onTap: () {
          if (failed) {
            unawaited(session.retry());
          } else if (active) {
            session.pause();
          } else {
            session.setPlaying(true);
          }
        },
        child: ToggleIconSwitcher(
          child: loading
              ? SizedBox.square(
                  key: const ValueKey('loading-pause'),
                  dimension: 26,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      const Icon(Icons.pause_rounded, size: CineIconSize.sm),
                    ],
                  ),
                )
              : Icon(icon, key: ValueKey(icon), size: CineIconSize.lg),
        ),
      );
    },
  );
}

class _DockAction extends StatelessWidget {
  const _DockAction({
    required this.label,
    required this.onTap,
    required this.child,
    this.haptic = CineHaptic.selection,
  });
  final String label;
  final VoidCallback? onTap;
  final Widget child;
  final CineHaptic haptic;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: CinePressable(
      onTap: onTap,
      semanticLabel: label,
      haptic: haptic,
      borderRadius: _actionRadius,
      child: child,
    ),
  );
}

class _DismissFeedback extends StatelessWidget {
  const _DismissFeedback({required this.alignment});
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.error, borderRadius: _radius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CineSpace.spaceLG),
          child: Align(
            alignment: alignment,
            child: Icon(Icons.close_rounded, color: colors.onError),
          ),
        ),
      ),
    );
  }
}

class _ProgressLight extends StatelessWidget {
  const _ProgressLight({required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: PlaybackProgressBuilder(
      player: session.player,
      listenBuffer: false,
      minInterval: const Duration(seconds: 1),
      builder: (context) {
        final state = session.player.state;
        final duration = state.duration.inMilliseconds;
        return _ProgressTrack(
          progress: duration > 0
              ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
              : 0,
        );
      },
    ),
  );
}

class _ProgressTrack extends StatelessWidget {
  const _ProgressTrack({required this.progress});
  final double progress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: tr('播放进度'),
      value: '${(progress * 100).round()}%',
      child: ColoredBox(
        color: colors.primary.withValues(alpha: 0.14),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            heightFactor: 1,
            widthFactor: progress,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: _actionRadius,
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [
                    colors.primary,
                    Color.lerp(colors.primary, colors.onPrimary, 0.26)!,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
