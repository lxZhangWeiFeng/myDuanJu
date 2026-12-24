import 'package:flutter/material.dart';

import '../../theme/motion.dart';
import '../../widgets/contained_slider.dart';
import '../../player/danmaku_availability.dart';
import 'android_player_chrome.dart';

class AndroidPlayerProgress extends StatelessWidget {
  const AndroidPlayerProgress({
    super.key,
    required this.slider,
    required this.elapsed,
    required this.total,
    required this.dragging,
    this.availability = const [],
  });

  final Slider slider;
  final String elapsed;
  final String total;
  final bool dragging;
  final List<double> availability;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primaryFixedDim;
    final timeStyle = playerStatusStyle.copyWith(
      fontSize: 11,
      color: Colors.white.withValues(alpha: .92),
      shadows: playerOverlayShadows,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 2.0,
        child: Row(
          textDirection: TextDirection.ltr,
          spacing: 4,
          children: [
            Flexible(
              child: Text(
                elapsed,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: timeStyle,
              ),
            ),
            Expanded(
              flex: 3,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: dragging ? 1 : 0),
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                child: SizedBox(
                  height: kMinInteractiveDimension,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (availability.isNotEmpty)
                        IgnorePointer(
                          child: CustomPaint(
                            painter: DanmakuAvailabilityPainter(availability),
                          ),
                        ),
                      ContainedSlider(slider: slider),
                    ],
                  ),
                ),
                builder: (context, amount, child) => SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2.5 + 1.5 * amount,
                    activeTrackColor: accent,
                    thumbColor: accent,
                    inactiveTrackColor: Colors.white.withValues(alpha: .3),
                    secondaryActiveTrackColor: Colors.white.withValues(
                      alpha: .5,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    thumbShape: RoundSliderThumbShape(
                      enabledThumbRadius: 4.75 + 1.75 * amount,
                      disabledThumbRadius: 4.75,
                      elevation: 0,
                      pressedElevation: 0,
                    ),
                    overlayShape: SliderComponentShape.noOverlay,
                    trackShape: const RectangularSliderTrackShape(),
                    showValueIndicator: ShowValueIndicator.never,
                  ),
                  child: child!,
                ),
              ),
            ),
            Flexible(
              child: Text(
                total,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: timeStyle.copyWith(color: playerMuted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
