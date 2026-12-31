import 'package:flutter/material.dart';

import '../components/cine_cards.dart';
import '../theme/app_design.dart';
import 'contained_slider.dart';

class SliderTile extends StatefulWidget {
  const SliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.subtitle,
    this.divisions,
    this.label,
    this.cineSettings = false,
    this.padding = const EdgeInsets.fromLTRB(0, 10, 0, 6),
  });

  final String title;
  final String? subtitle;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double value)? label;
  final ValueChanged<double> onChanged;
  final EdgeInsetsGeometry padding;
  final bool cineSettings;

  @override
  State<SliderTile> createState() => _SliderTileState();
}

class _SliderTileState extends State<SliderTile> {
  double? _draft;
  bool _dragging = false;

  @override
  void didUpdateWidget(SliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) _draft = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final value = _draft ?? widget.value;
    final cine = widget.cineSettings && useCineUi(context);
    final design = cine ? AppDesign.of(context) : null;
    final labelText = widget.label?.call(value) ?? '${(value * 100).round()}%';
    final label = Text(
      labelText,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: colors.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      widget.title,
                      style: design?.cardTitle ?? theme.textTheme.bodyLarge,
                    ),
                    if (widget.subtitle case final subtitle?)
                      Text(
                        subtitle,
                        style:
                            design?.meta ??
                            theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                      ),
                  ],
                ),
              ),
              if (cine)
                Flexible(
                  child: CineBadge(
                    label: labelText,
                    tone: CineBadgeTone.accent,
                  ),
                )
              else
                label,
            ],
          ),
          SizedBox(
            height: cine ? 48 : 40,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: cine ? 5 : 4,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              ),
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(navigationMode: NavigationMode.directional),
                child: ContainedSlider(
                  slider: Slider(
                    value: value.clamp(widget.min, widget.max),
                    min: widget.min,
                    max: widget.max,
                    divisions: widget.divisions,
                    label: widget.label?.call(value),
                    semanticFormatterCallback: widget.label,
                    onChangeStart: (_) => _dragging = true,
                    onChanged: (next) {
                      setState(() => _draft = next);
                      if (!_dragging) widget.onChanged(next);
                    },
                    onChangeEnd: (next) {
                      _dragging = false;
                      if (next == widget.value) {
                        setState(() => _draft = null);
                      } else {
                        widget.onChanged(next);
                      }
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
