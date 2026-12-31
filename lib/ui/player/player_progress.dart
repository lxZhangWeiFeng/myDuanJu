import 'package:flutter/material.dart';

import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import 'danmaku_availability.dart';
import 'player_chrome.dart';

class PlayerProgress extends StatefulWidget {
  const PlayerProgress({
    super.key,
    required this.slider,
    required this.elapsed,
    required this.total,
    required this.dragging,
    this.availability = const [],
    this.onHoverFraction,
  });

  final Slider slider;
  final String elapsed;
  final String total;
  final bool dragging;
  final List<double> availability;
  final ValueChanged<double?>? onHoverFraction;

  @override
  State<PlayerProgress> createState() => _PlayerProgressState();
}

class _PlayerProgressState extends State<PlayerProgress> {
  static const _inset = 7.0;
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final timeStyle = playerStatusStyle.copyWith(
      fontSize: 11,
      color: Colors.white.withValues(alpha: .92),
      shadows: playerOverlayShadows,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 2.0,
        child: LayoutBuilder(
          builder: (context, box) {
            final timeBounds = BoxConstraints(maxWidth: box.maxWidth * .22);
            return Row(
              textDirection: TextDirection.ltr,
              spacing: 4,
              children: [
                ConstrainedBox(
                  constraints: timeBounds,
                  child: Text(
                    widget.elapsed,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: timeStyle,
                  ),
                ),
                Expanded(child: LayoutBuilder(builder: _track)),
                ConstrainedBox(
                  constraints: timeBounds,
                  child: Text(
                    widget.total,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: timeStyle.copyWith(color: playerMuted),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _track(BuildContext context, BoxConstraints constraints) {
    final accent = Theme.of(context).colorScheme.primaryFixedDim;
    final length = constraints.maxWidth - 2 * _inset;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) {
        setState(() => _hovering = false);
        widget.onHoverFraction?.call(null);
      },
      onHover: widget.onHoverFraction == null || length <= 0
          ? null
          : (event) {
              widget.onHoverFraction!(
                ((event.localPosition.dx - _inset) / length).clamp(0.0, 1.0),
              );
            },
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: widget.dragging || _hovering ? 1 : 0),
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        child: SizedBox(
          height: kMinInteractiveDimension,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.availability.isNotEmpty &&
                  length >= widget.availability.length / 2)
                IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: _inset),
                    child: CustomPaint(
                      painter: DanmakuAvailabilityPainter(widget.availability),
                    ),
                  ),
                ),
              ContainedSlider(slider: widget.slider),
            ],
          ),
        ),
        builder: (context, amount, child) => SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2.5 + 1.5 * amount,
            activeTrackColor: accent,
            thumbColor: accent,
            inactiveTrackColor: Colors.white.withValues(alpha: .3),
            secondaryActiveTrackColor: Colors.white.withValues(alpha: .5),
            padding: const EdgeInsets.symmetric(horizontal: _inset),
            thumbShape: RoundSliderThumbShape(
              enabledThumbRadius: 4.75 + 1.75 * amount,
              disabledThumbRadius: 4.75,
              elevation: 0,
              pressedElevation: 0,
            ),
            overlayShape: SliderComponentShape.noOverlay,
            trackShape: const RoundedRectSliderTrackShape(),
            showValueIndicator: ShowValueIndicator.never,
          ),
          child: child!,
        ),
      ),
    );
  }
}
