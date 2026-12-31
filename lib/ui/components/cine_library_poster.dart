import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import 'cine_cards.dart';
import 'cine_poster_card.dart';
import 'cine_pressable.dart';

double cineWatchProgress(WatchEntry? watch, {int? episodes}) {
  if (watch == null) return 0;
  final fraction = watch.finished
      ? 1.0
      : watch.duration > 0
      ? (watch.position / watch.duration).clamp(0.0, 1.0)
      : 0.0;
  final total = episodes ?? watch.drama.episodes;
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

  static SliverGridDelegateWithFixedCrossAxisCount gridDelegate(
    BuildContext context,
    double width, {
    int minColumns = 4,
  }) {
    final compact = AppBreakpoints.isCompact(width);
    final columns = compact
        ? (width < 180
              ? 1
              : width < 285
              ? 2
              : 3)
        : (width / 156).floor().clamp(minColumns, 8);
    final gap = compact ? 12.0 : 16.0;
    final tile = (width - gap * (columns - 1)) / columns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: gap,
      mainAxisExtent: extentFor(context, tile, hasMeta: true),
    );
  }

  static double extentFor(
    BuildContext context,
    double width, {
    bool hasMeta = false,
  }) {
    final extent = CinePosterTile.extentFor(context, width);
    if (!hasMeta) return extent;
    return extent +
        CineSpace.spaceXXS +
        CinePosterTextLine.heightOf(context, AppDesign.of(context).meta);
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final checked = selected == true;
    final accent = checked || (selected == null && highlighted);
    return CinePressable(
      expand: true,
      hoverColor: Colors.transparent,
      semanticLabel: [drama.title, ?badge, caption, ?meta].join(tr('，')),
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
      haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
      borderRadius: const BorderRadius.all(
        Radius.circular(CineRadius.radiusPoster),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: CinePosterTile.aspectRatio,
            child: CinePosterFrame(
              highlighted: accent,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DramaCover(
                    drama: drama,
                    radius: 0,
                    details: false,
                    smartFill: isCompactUi(context),
                    adaptiveDecode: true,
                  ),
                  if (badge case final badge?)
                    PositionedDirectional(
                      start: CineSpace.spaceXS,
                      end: selected == null ? CineSpace.spaceXS : 36,
                      top: CineSpace.spaceXS,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: CineBadge(label: badge, tone: badgeTone),
                      ),
                    ),
                  if (selected != null)
                    PositionedDirectional(
                      end: 6,
                      top: 6,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: checked
                              ? colors.primary
                              : const Color(0xB80E1016),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white70),
                        ),
                        child: checked
                            ? Icon(
                                Icons.check_rounded,
                                size: CineIconSize.md,
                                color: colors.onPrimary,
                              )
                            : null,
                      ),
                    ),
                  if (progress case final progress?)
                    Positioned(
                      left: CineSpace.spaceXS,
                      right: CineSpace.spaceXS,
                      bottom: CineSpace.spaceXS,
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(
                          CineRadius.radiusPill,
                        ),
                        backgroundColor: const Color(0x990B0C10),
                        color: colors.primary,
                        stopIndicatorColor: Colors.transparent,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: CineSpace.spaceXS),
          CinePosterTextLine(
            text: drama.title,
            style: design.cardTitle,
            lines: 2,
          ),
          const SizedBox(height: CineSpace.spaceXXS),
          CinePosterTextLine(
            text: caption,
            style: design.meta.copyWith(
              color: accent ? colors.primary : design.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (meta case final meta?) ...[
            const SizedBox(height: CineSpace.spaceXXS),
            CinePosterTextLine(text: meta, style: design.meta),
          ],
        ],
      ),
    );
  }
}
