import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../../theme/app_design.dart';
import '../../theme/motion.dart';
import '../../components/cine_browse.dart';
import '../../components/cine_cards.dart';
import '../../components/cine_pressable.dart';

class AndroidSeasonStrip extends StatefulWidget {
  const AndroidSeasonStrip({
    super.key,
    required this.seasons,
    required this.current,
    required this.store,
    required this.onSelected,
    this.currentStatus,
  });

  final List<DramaSeason> seasons;
  final String current;
  final LocalStore store;
  final ValueChanged<DramaSeason> onSelected;
  final String? currentStatus;

  @override
  State<AndroidSeasonStrip> createState() => _AndroidSeasonStripState();
}

class _AndroidSeasonStripState extends State<AndroidSeasonStrip> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(covariant AndroidSeasonStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.current != oldWidget.current ||
        widget.seasons != oldWidget.seasons) {
      _reveal(animate: true);
    }
  }

  void _reveal({required bool animate}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final index = widget.seasons.indexWhere(
          (season) => season.drama.id == widget.current,
        );
        if (index < 0) return;
        final position = _scroll.position;
        final extent = _extent(context);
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

  double _extent(BuildContext context) =>
      math.max(132, MediaQuery.textScalerOf(context).scale(14) * 8 + 22);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final height = math.max(
      84.0,
      39 + scaler.scale(13.5) * 1.32 + scaler.scale(11.5) * 2.6,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        CineSectionHeader(title: tr('系列多季'), count: widget.seasons.length),
        SizedBox(
          height: height,
          child: ListView.builder(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            itemExtent: _extent(context),
            itemCount: widget.seasons.length,
            itemBuilder: (context, index) {
              final season = widget.seasons[index];
              final active = season.drama.id == widget.current;
              return Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: _SeasonCard(
                  key: ValueKey(season.drama.id),
                  season: season,
                  active: active,
                  currentStatus: widget.currentStatus,
                  watch: widget.store.watched(season.drama.id),
                  onSelect: () => widget.onSelected(season),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SeasonCard extends StatelessWidget {
  const _SeasonCard({
    super.key,
    required this.season,
    required this.active,
    required this.watch,
    required this.onSelect,
    required this.currentStatus,
  });

  final DramaSeason season;
  final bool active;
  final WatchEntry? watch;
  final VoidCallback onSelect;
  final String? currentStatus;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final ink = active ? colors.onPrimaryContainer : design.textPrimary;
    final entry = watch;
    final count = season.drama.episodes;
    final status = active && currentStatus != null
        ? currentStatus!
        : entry != null
        ? entry.finished && count > 0 && entry.episode >= count
              ? tr('已看完')
              : tr('看至第{0}集', [entry.episode])
        : season.upcoming
        ? season.onlineLabel ?? tr('待上线')
        : active
        ? tr('正在浏览')
        : tr('共 {0} 集', [count]);
    final progress = entry != null && count > 0
        ? ((entry.episode -
                      (entry.finished ? 0 : 1) +
                      (entry.finished || entry.duration <= 0
                          ? 0
                          : (entry.position / entry.duration).clamp(
                              0.0,
                              1.0,
                            ))) /
                  count)
              .clamp(0.0, 1.0)
        : null;
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));
    return CinePressable(
      expand: true,
      selected: active,
      haptic: CineHaptic.selection,
      semanticLabel: '${season.label} · ${season.drama.title} · $status',
      onTap: onSelect,
      borderRadius: radius,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: active ? colors.primaryContainer : design.surfaceCard,
          borderRadius: radius,
          border: Border.all(color: active ? colors.primary : design.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Row(
              spacing: 4,
              children: [
                Expanded(
                  child: Text(
                    season.label,
                    style: tabular(design.cardTitle).copyWith(color: ink),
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
              style: design.meta.copyWith(color: ink),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              status,
              style: tabular(
                design.meta,
              ).copyWith(color: active ? ink : design.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (progress != null)
              LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                stopIndicatorColor: Colors.transparent,
                borderRadius: cinePillRadius,
              ),
          ],
        ),
      ),
    );
  }
}
