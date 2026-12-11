import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'focus_ring.dart';

class FilterPills<T> extends StatelessWidget {
  const FilterPills({
    super.key,
    required this.groupLabel,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelect,
    this.tooltipOf,
    this.padding = EdgeInsets.zero,
  });

  final String groupLabel;
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelect;
  final String? Function(T)? tooltipOf;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Semantics(
    label: groupLabel,
    container: true,
    explicitChildNodes: true,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        spacing: 8,
        children: [
          for (final value in values)
            FocusRing(
              key: ValueKey(value),
              radius: 8,
              child: ChoiceChip(
                tooltip: tooltipOf?.call(value),
                label: Text(labelOf(value)),
                selected: value == selected,
                showCheckmark: false,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                onSelected: (_) {
                  if (value != selected) {
                    unawaited(HapticFeedback.selectionClick());
                  }
                  onSelect(value);
                },
              ),
            ),
        ],
      ),
    ),
  );
}
