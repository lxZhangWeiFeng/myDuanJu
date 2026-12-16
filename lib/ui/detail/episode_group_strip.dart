import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../drama_details.dart';
import '../../models.dart';
import '../theme/motion.dart';

class EpisodeGroupStrip extends StatefulWidget {
  const EpisodeGroupStrip({
    super.key,
    required this.details,
    required this.reversed,
    required this.labelStyle,
    required this.minimumHeight,
    required this.chipPadding,
    required this.spacing,
    this.padding = EdgeInsets.zero,
    required this.chipBuilder,
  });

  final DramaDetails details;
  final bool reversed;
  final TextStyle labelStyle;
  final double minimumHeight;
  final double chipPadding;
  final double spacing;
  final EdgeInsetsGeometry padding;
  final Widget Function(int group) chipBuilder;

  @override
  State<EpisodeGroupStrip> createState() => _EpisodeGroupStripState();
}

class _EpisodeGroupStripState extends State<EpisodeGroupStrip> {
  final _scroll = ScrollController(keepScrollOffset: false);
  (List<Episode>, TextStyle, TextScaler, TextDirection, Locale?)? _measurement;
  Size _labelSize = Size.zero;
  (int, int, bool, double, double, double, TextDirection)? _target;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Size _measureLabels(BuildContext context) {
    final details = widget.details;
    final style = DefaultTextStyle.of(context).style.merge(widget.labelStyle);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final measurement = (details.episodes, style, scaler, direction, locale);
    if (_measurement == measurement) return _labelSize;
    _measurement = measurement;
    final painter = TextPainter(
      textScaler: scaler,
      textDirection: direction,
      locale: locale,
      maxLines: 1,
    );
    var width = 0.0;
    var height = 0.0;
    for (var group = 0; group < details.groupCount; group++) {
      painter.text = TextSpan(text: details.groupLabel(group), style: style);
      painter.layout();
      width = math.max(width, painter.width);
      height = math.max(height, painter.height);
    }
    painter.dispose();
    return _labelSize = Size(width.ceilToDouble(), height.ceilToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final details = widget.details;
    final label = _measureLabels(context);
    final chipExtent = label.width + widget.chipPadding * 2;
    final itemExtent = chipExtent + widget.spacing;
    final count = details.groupCount;
    final page = details.pageOf(details.group, reversed: widget.reversed);
    final direction = Directionality.of(context);
    final padding = widget.padding.resolve(direction);
    final leading = direction == TextDirection.ltr
        ? padding.left
        : padding.right;
    return SizedBox(
      height: math.max(widget.minimumHeight, label.height + 16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = constraints.maxWidth;
          final target = (
            page,
            count,
            widget.reversed,
            itemExtent,
            viewport,
            leading,
            direction,
          );
          if (_target != target) {
            _target = target;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _target != target || !_scroll.hasClients) return;
              final position = _scroll.position;
              final offset =
                  (leading + page * itemExtent + (chipExtent - viewport) / 2)
                      .clamp(position.minScrollExtent, position.maxScrollExtent)
                      .toDouble();
              if ((position.pixels - offset).abs() < .5) return;
              final duration = Motion.of(context, Motion.short);
              if (duration == Duration.zero) {
                _scroll.jumpTo(offset);
              } else {
                unawaited(
                  _scroll.animateTo(
                    offset,
                    duration: duration,
                    curve: Motion.standard,
                  ),
                );
              }
            });
          }
          return ListView.builder(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: widget.padding,
            itemExtent: itemExtent,
            itemCount: count,
            itemBuilder: (context, index) => Padding(
              padding: EdgeInsetsDirectional.only(end: widget.spacing),
              child: widget.chipBuilder(
                details.groupAt(index, reversed: widget.reversed),
              ),
            ),
          );
        },
      ),
    );
  }
}
