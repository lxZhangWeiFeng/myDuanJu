import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import 'cine_cards.dart';
import 'cine_poster_card.dart';
import 'cine_pressable.dart';

double cineWatchProgress(WatchEntry? watch) {
  if (watch == null) return 0;
  final fraction = watch.finished
      ? 1.0
      : watch.duration > 0
      ? (watch.position / watch.duration).clamp(0.0, 1.0)
      : 0.0;
  final total = watch.drama.episodes;
  return total <= 0
      ? fraction
      : ((watch.episode - 1 + fraction) / total).clamp(0.0, 1.0);
}

String cineWatchCaption(WatchEntry watch) =>
    watch.finished &&
        watch.drama.episodes > 0 &&
        watch.episode >= watch.drama.episodes
    ? tr('已看完')
    : tr('看到第 {0} 集', [watch.episode]);

class CineLibraryPoster extends StatelessWidget {
  const CineLibraryPoster({
    super.key,
    required this.drama,
    required this.caption,
    required this.onTap,
    this.meta,
    this.badge,
    this.progress,
    this.selected,
    this.highlighted = false,
    this.onLongPress,
    this.badgeTone = CineBadgeTone.update,
  });

  final Drama drama;
  final String caption;
  final String? meta;
  final String? badge;
  final double? progress;
  final bool? selected;
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final CineBadgeTone badgeTone;
  static const _padding = 6.0;
  static const _radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));

  static double _line(BuildContext context, TextStyle style) =>
      MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;

  static double extentFor(
    BuildContext context,
    double width, {
    bool hasMeta = false,
  }) {
    final design = AppDesign.of(context);
    return ((width - _padding * 2) / CinePosterTile.aspectRatio +
            _padding * 2 +
            8 +
            _line(context, design.cardTitle) * 2 +
            _line(context, design.meta) * (hasMeta ? 2 : 1) +
            (hasMeta ? 4 : 2))
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final selected = this.selected == true;
    Widget line(String value, TextStyle style, {int lines = 1}) => SizedBox(
      height: _line(context, style) * lines,
      child: Text(
        value,
        style: style,
        overflow: TextOverflow.ellipsis,
        maxLines: lines,
      ),
    );
    return CinePressable(
      expand: true,
      semanticLabel: [drama.title, ?badge, caption, ?meta].join(tr('，')),
      selected: this.selected,
      onTap: onTap,
      onLongPress: onLongPress,
      haptic: this.selected == null ? CineHaptic.light : CineHaptic.selection,
      borderRadius: _radius,
      child: CineGroupedCard(
        padding: const EdgeInsets.all(_padding),
        borderColor: selected ? colors.primary : null,
        color: selected
            ? colors.primaryContainer
            : highlighted
            ? Color.alphaBlend(
                colors.primary.withValues(alpha: .10),
                design.surfaceCard,
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: CinePosterTile.aspectRatio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(CineRadius.radiusSM),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DramaCover(
                      drama: drama,
                      radius: 0,
                      details: false,
                      smartFill:
                          AppScope.formFactorOf(context) == FormFactor.phone,
                      adaptiveDecode: true,
                    ),
                    if (badge case final badge?)
                      PositionedDirectional(
                        start: 4,
                        end: this.selected == null ? 4 : 26,
                        top: 4,
                        child: Align(
                          alignment: AlignmentDirectional.topStart,
                          child: CineBadge(label: badge, tone: badgeTone),
                        ),
                      ),
                    if (this.selected != null)
                      PositionedDirectional(
                        end: 4,
                        top: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: selected
                                ? colors.primary
                                : const Color(0xB8000000),
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Icon(
                              selected
                                  ? Icons.check_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              size: 15,
                              color: selected ? colors.onPrimary : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (progress case final progress?)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3,
                          backgroundColor: const Color(0xA6000000),
                          stopIndicatorColor: Colors.transparent,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            line(
              drama.title,
              design.cardTitle.copyWith(
                color: selected
                    ? colors.onPrimaryContainer
                    : design.textPrimary,
              ),
              lines: 2,
            ),
            const SizedBox(height: 2),
            line(
              caption,
              design.meta.copyWith(
                color: selected
                    ? colors.onPrimaryContainer
                    : design.textSecondary,
              ),
            ),
            if (meta case final meta?) ...[
              const SizedBox(height: 2),
              line(
                meta,
                design.meta.copyWith(
                  color: selected
                      ? colors.onPrimaryContainer
                      : design.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
