import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../models.dart';
import '../../theme/app_design.dart';
import '../../components/cine_pressable.dart';

class AndroidPlayerEpisodeCell extends StatelessWidget {
  const AndroidPlayerEpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
  });

  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final detail =
        marker ??
        (current
            ? Icons.equalizer_rounded
            : watched
            ? Icons.check_rounded
            : null);
    final label = named ? episode.label : '${episode.number}';
    final status = current
        ? tr('正在播放')
        : watched
        ? tr('已看过')
        : tr('未观看');
    final foreground = current || selected == true
        ? colors.onPrimaryContainer
        : watched
        ? design.textSecondary
        : design.textPrimary;
    final radius = BorderRadius.circular(
      named ? CineRadius.radiusSM : CineRadius.radiusXS,
    );
    final vip = DecoratedBox(
      decoration: BoxDecoration(
        color: design.vipGold,
        borderRadius: named
            ? BorderRadius.circular(CineRadius.radiusPill)
            : const BorderRadius.only(
                topRight: Radius.circular(CineRadius.radiusXS),
                bottomLeft: Radius.circular(CineRadius.radiusXS),
              ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        child: Text(
          'VIP',
          style: TextStyle(
            color: design.onVipGold,
            fontSize: 9,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
    final number = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tabular(design.cardTitle).copyWith(color: foreground),
    );
    return CinePressable(
      expand: true,
      onTap: onPressed,
      haptic: CineHaptic.selection,
      selected: selected ?? current,
      borderRadius: radius,
      semanticLabel: [
        named ? label : tr('第 {0} 集', [episode.number]),
        status,
        if (episode.vip) 'VIP',
        if (marker != null)
          marker == Icons.check_rounded ? tr('已下载') : tr('下载中'),
      ].join(tr('，')),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: selected == true ? colors.primary : design.hairline,
            width: selected == true ? 2 : 1,
          ),
          color: current || selected == true
              ? colors.primaryContainer
              : watched
              ? design.surfaceCard
              : design.surfaceElevated,
        ),
        child: named
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  spacing: 8,
                  children: [
                    if (detail != null)
                      Icon(detail, size: CineIconSize.md, color: foreground),
                    Expanded(child: number),
                    if (episode.vip) vip,
                  ],
                ),
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(5, episode.vip ? 10 : 4, 5, 4),
                    child: Center(
                      child: FittedBox(fit: BoxFit.scaleDown, child: number),
                    ),
                  ),
                  if (detail != null)
                    PositionedDirectional(
                      start: 4,
                      top: 4,
                      child: Icon(detail, size: 12, color: foreground),
                    ),
                  if (episode.vip) Positioned(right: 0, top: 0, child: vip),
                ],
              ),
      ),
    );
  }
}
