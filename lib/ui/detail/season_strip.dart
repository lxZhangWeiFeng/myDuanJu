import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_library_poster.dart';
import '../components/cine_pressable.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';

class SeasonStrip extends StatefulWidget {
  const SeasonStrip({
    super.key,
    required this.seasons,
    required this.current,
    required this.store,
    required this.metaSize,
    required this.tagSize,
    required this.sectionSize,
    required this.currentStatus,
    required this.collapsed,
    required this.onSelected,
  });
  final bool collapsed;
  final List<DramaSeason> seasons;
  final String current;
  final LocalStore store;
  final double metaSize, tagSize, sectionSize;
  final String currentStatus;
  final ValueChanged<DramaSeason> onSelected;

  @override
  State<SeasonStrip> createState() => _SeasonStripState();
}

class _SeasonStripState extends State<SeasonStrip> {
  static const _padding = 10.0;
  static const _spacing = 4.0;
  static const _progressHeight = 3.0;
  double get _cardWidth => math.max(
    132,
    MediaQuery.textScalerOf(
              context,
            ).scale(math.max(widget.metaSize, widget.tagSize)) *
            8 +
        2 * _padding +
        _spacing,
  );

  double get _cardHeight {
    final design = AppDesign.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final metaLines = widget.seasons.any((season) => season.onlineLabel != null)
        ? 3
        : 2;
    final title = math.max(
      CineIconSize.xs,
      (scaler.scale(widget.metaSize) * design.cardTitle.height!).ceilToDouble(),
    );
    final meta = (scaler.scale(widget.tagSize) * design.meta.height!)
        .ceilToDouble();
    return 2 * (_padding + 1) +
        title +
        metaLines * (meta + _spacing) +
        _spacing +
        _progressHeight;
  }

  static const _gap = 8.0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(SeasonStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current != widget.current ||
        oldWidget.seasons != widget.seasons ||
        oldWidget.collapsed != widget.collapsed) {
      _reveal(animate: true);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal({required bool animate}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final index = widget.seasons.indexWhere(
          (season) => season.drama.id == widget.current,
        );
        if (index < 0) return;
        final position = _scroll.position;
        final extent = _cardWidth + _gap;
        final offset =
            (index * extent - (position.viewportDimension - extent) / 2).clamp(
              0.0,
              position.maxScrollExtent,
            );
        final duration = animate
            ? Motion.of(context, Motion.medium)
            : Duration.zero;
        if (duration == Duration.zero) {
          _scroll.jumpTo(offset);
        } else {
          _scroll.animateTo(offset, duration: duration, curve: Motion.standard);
        }
      });

  void _openMenu() {
    final width = _cardWidth;
    final height = _cardHeight;
    unawaited(
      showAnchoredPanel<void>(
        context: context,
        width: context.size!.width,
        builder: (_) => GridView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.all(12),
          itemCount: widget.seasons.length,
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: width,
            mainAxisExtent: height,
            mainAxisSpacing: _gap,
            crossAxisSpacing: _gap,
          ),
          itemBuilder: (menu, index) =>
              _card(menu, widget.seasons[index], (season) {
                Navigator.pop(menu);
                widget.onSelected(season);
              }),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final background = colors.surfaceContainerHighest.withValues(alpha: .55);
    final currentLabel = widget.seasons
        .where((season) => season.drama.id == widget.current)
        .firstOrNull
        ?.label;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: 8,
            children: [
              Flexible(
                flex: 5,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.layers_rounded,
                      size: CineIconSize.sm,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      flex: 3,
                      child: Text(
                        tr('系列多季'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppDesign.of(
                          context,
                        ).sectionTitle.copyWith(fontSize: widget.sectionSize),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: .16),
                          borderRadius: cinePillRadius,
                        ),
                        child: Text(
                          tr('共 {0} 季', [widget.seasons.length]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: widget.tagSize,
                            color: colors.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                flex: 3,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.collapsed ? currentLabel ?? '' : tr('左右滑动切换'),
                        textAlign: TextAlign.end,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: widget.tagSize,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (widget.collapsed)
                      Icon(
                        Icons.expand_more_rounded,
                        size: CineIconSize.regular,
                        color: colors.onSurfaceVariant,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!widget.collapsed)
          SizedBox(
            height: _cardHeight + 8,
            child: ListView.builder(
              itemExtent: _cardWidth + _gap,
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              itemCount: widget.seasons.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsetsDirectional.only(end: _gap),
                child: _card(context, widget.seasons[index], widget.onSelected),
              ),
            ),
          ),
      ],
    );
    if (widget.collapsed) {
      return Material(
        color: background,
        borderRadius: BorderRadius.circular(CineRadius.radiusCard),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openMenu,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
            child: content,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(CineRadius.radiusCard),
      ),
      child: content,
    );
  }

  Widget _card(
    BuildContext context,
    DramaSeason season,
    ValueChanged<DramaSeason> onSelected,
  ) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = season.drama.id == widget.current;
    final online = season.onlineLabel;
    final ink = active ? colors.onPrimaryContainer : design.textPrimary;
    final entry = widget.store.watched(season.drama.id);
    final count = season.drama.episodes;
    final status = active
        ? widget.currentStatus
        : entry != null
        ? entry.finished && count > 0 && entry.episode >= count
              ? tr('已看完')
              : tr('看至第{0}集', [entry.episode])
        : season.upcoming
        ? online ?? tr('待上线')
        : count > 0
        ? tr('共 {0} 集', [count])
        : '';
    final progress = entry != null && count > 0
        ? cineWatchProgress(entry, episodes: count)
        : null;
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));
    return CinePressable(
      key: ValueKey(season.drama.id),
      expand: true,
      selected: active,
      haptic: CineHaptic.selection,
      semanticLabel: [
        season.label,
        season.drama.title,
        if (status.isNotEmpty) status,
        if (online != null && online != status) online,
      ].join(' · '),
      onTap: active ? null : () => onSelected(season),
      borderRadius: radius,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        padding: const EdgeInsets.all(_padding),
        decoration: BoxDecoration(
          color: active ? colors.primaryContainer : design.surfaceCard,
          borderRadius: radius,
          border: Border.all(color: active ? colors.primary : design.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _spacing,
          children: [
            Row(
              spacing: _spacing,
              children: [
                Expanded(
                  child: Text(
                    season.label,
                    style: design.cardTitle.copyWith(
                      color: ink,
                      fontSize: widget.metaSize,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (active)
                  Icon(
                    Icons.radio_button_checked_rounded,
                    color: ink,
                    size: CineIconSize.xs,
                  ),
              ],
            ),
            Text(
              season.drama.title,
              style: design.meta.copyWith(color: ink, fontSize: widget.tagSize),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (status.isNotEmpty)
              Text(
                status,
                style: design.meta.copyWith(
                  fontSize: widget.tagSize,
                  color: active ? ink : design.textSecondary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            if (online != null && online != status)
              Text(
                online,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: design.meta.copyWith(
                  fontSize: widget.tagSize,
                  color: active ? ink : design.textSecondary,
                ),
              ),
            if (progress != null)
              LinearProgressIndicator(
                value: progress,
                minHeight: _progressHeight,
                stopIndicatorColor: Colors.transparent,
                borderRadius: cinePillRadius,
              ),
          ],
        ),
      ),
    );
  }
}
