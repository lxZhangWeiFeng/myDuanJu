import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import 'detail_metrics.dart';

class DetailInfoPill extends StatelessWidget {
  const DetailInfoPill({
    super.key,
    required this.label,
    this.icon,
    this.background,
    this.foreground,
  });
  final String label;
  final IconData? icon;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fg = foreground ?? colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: background ?? colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 3,
        children: [
          if (icon case final icon?) Icon(icon, size: 13, color: fg),
          Flexible(
            child: Text(
              label,
              style: AppDesign.of(context).meta.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.2,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class DetailGroupChip extends StatelessWidget {
  const DetailGroupChip({
    super.key,
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
  });
  final String label;
  final bool selected;
  final DetailMetrics metrics;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final m = metrics;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(m.chipRadius),
    );
    final padding = EdgeInsets.symmetric(horizontal: m.chipPadding);
    final size = Size(0, m.chip);
    return FocusRing(
      radius: m.chipRadius,
      child: selected
          ? FilledButton.tonal(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                textStyle: TextStyle(
                  fontSize: m.chipText,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(label),
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                foregroundColor: colors.onSurfaceVariant,
                side: BorderSide(color: colors.outlineVariant),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              child: Text(label),
            ),
    );
  }
}

class DetailEpisodeCell extends StatelessWidget {
  const DetailEpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    required this.metrics,
    required this.current,
    required this.watched,
    required this.onPressed,
  });
  final Episode episode;
  final bool named;
  final DetailMetrics metrics;
  final bool current;
  final bool watched;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final design = AppDesign.of(context);
    final radius = BorderRadius.circular(metrics.cellRadius);
    final style = TextStyle(
      height: 1.2,
      fontSize: named && metrics.columns == 0
          ? design.cardTitle.fontSize
          : metrics.cellText,
      fontWeight: current
          ? FontWeight.w800
          : watched
          ? FontWeight.w400
          : FontWeight.w600,
      color: current
          ? colors.onPrimaryContainer
          : watched
          ? colors.onSurfaceVariant
          : colors.onSurface,
    );
    return FocusRing(
      radius: metrics.cellRadius,
      child: Semantics(
        button: true,
        selected: current,
        onTap: onPressed,
        label: [
          named ? episode.label : tr('第 {0} 集', [episode.number]),
          if (episode.vip) 'VIP',
        ].join(tr('，')),
        excludeSemantics: true,
        child: Material(
          color: current ? colors.primaryContainer : colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: current
                ? BorderSide(
                    color: colors.primary.withValues(alpha: 0.7),
                    width: 1.5,
                  )
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: named ? 12 : 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: named
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  if (episode.vip)
                    Text(
                      'VIP',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: design.micro.copyWith(
                        fontWeight: FontWeight.w800,
                        color: design.vipGold,
                      ),
                    ),
                  Flexible(
                    child: named
                        ? Row(
                            spacing: 6,
                            children: [
                              if (current)
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: CineIconSize.sm,
                                  color: colors.primary,
                                ),
                              Expanded(
                                child: Text(
                                  episode.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: style,
                                ),
                              ),
                            ],
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 2,
                            children: [
                              if (current)
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 13,
                                  color: colors.primary,
                                ),
                              Flexible(
                                child: Text(
                                  '${episode.number}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: style,
                                ),
                              ),
                            ],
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

class DetailEpisodeGridSkeleton extends StatelessWidget {
  const DetailEpisodeGridSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final box = colors.surfaceContainerHigh.withValues(alpha: 0.65);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Container(
            width: 112,
            height: 20,
            decoration: BoxDecoration(
              color: box,
              borderRadius: BorderRadius.circular(CineRadius.radiusXS),
            ),
          ),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 15,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 54,
            ),
            itemBuilder: (_, _) => DecoratedBox(
              decoration: BoxDecoration(
                color: box,
                borderRadius: BorderRadius.circular(CineRadius.radiusControl),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
