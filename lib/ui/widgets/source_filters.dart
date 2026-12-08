import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import 'focus_ring.dart';
import 'search_field.dart';

enum SourceRatingFilter {
  all,
  general,
  restricted;

  String get label => switch (this) {
    all => tr('全部分级'),
    general => tr('非限制级'),
    restricted => tr('限制级'),
  };

  bool matches(bool adult) => this == all || adult == (this == restricted);
}

bool matchesSource(String name, String id, String query) =>
    matchesTitle(name, query) || matchesTitle(id, query);

class SourceSearchField extends StatelessWidget {
  const SourceSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.letterKeyboard = false,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final bool letterKeyboard;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: SearchField(
          hint: tr('搜索站源'),
          controller: controller,
          onChanged: (_) => onChanged(),
          onSubmitted: (_) => onChanged(),
          letterKeyboard: letterKeyboard,
        ),
      ),
      if (controller.text.isNotEmpty)
        FocusRing(
          radius: 20,
          child: IconButton(
            tooltip: tr('清空'),
            onPressed: () {
              controller.clear();
              onChanged();
            },
            icon: const Icon(Icons.close_rounded),
          ),
        ),
    ],
  );
}

class SourceFilterMenu<T extends Enum> extends StatelessWidget {
  const SourceFilterMenu({
    super.key,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
  });

  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: 8,
    child: DropdownButton<T>(
      value: value,
      isDense: true,
      underline: const SizedBox.shrink(),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      items: [
        for (final option in options)
          DropdownMenuItem<T>(value: option, child: Text(label(option))),
      ],
      onChanged: (next) {
        if (next != null && next != value) onChanged(next);
      },
    ),
  );
}
