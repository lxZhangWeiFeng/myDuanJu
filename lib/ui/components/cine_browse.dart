import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/search_field.dart' show clearSearchInput;
import '../widgets/translated_text.dart';
import '../shell/shell_metrics.dart';
import 'cine_cards.dart';
import 'cine_pressable.dart';
import 'glass_surface.dart';

const cinePillRadius = BorderRadius.all(Radius.circular(CineRadius.radiusPill));

const _searchRadius = BorderRadius.all(
  Radius.circular(CineRadius.radiusControl),
);

GlassTier? cinePageGlassTier(BuildContext context) {
  final shell = ShellMetrics.maybeOf(context);
  final shellOwnsFrost =
      shell != null && (shell.hasDockedBar || shell.hasNavDock);
  return !ShellForeground.of(context) || shellOwnsFrost
      ? GlassTier.tintedGlass
      : null;
}

class CineRoundAction extends StatelessWidget {
  const CineRoundAction({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.selected,
    this.haptic = CineHaptic.light,
    this.glow = false,
    this.optical = false,
    this.compact = false,
    this.focusNode,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool? selected;
  final CineHaptic haptic;
  final bool glow;
  final bool optical;
  final bool compact;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = selected == true;
    final ink = onPressed == null
        ? design.textSecondary.withValues(alpha: .5)
        : active
        ? colors.onPrimaryContainer
        : design.textPrimary;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: CinePressable(
        focusNode: focusNode,
        autofocus: autofocus,
        onTap: onPressed,
        selected: selected,
        haptic: haptic,
        semanticLabel: label,
        borderRadius: cinePillRadius,
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.short),
          width: compact ? 32 : 36,
          height: compact ? 32 : 36,
          decoration: BoxDecoration(
            color: active
                ? colors.primaryContainer
                : optical
                ? design.surfaceCard
                : design.surfaceElevated,
            shape: BoxShape.circle,
            border: Border.all(
              color: active
                  ? colors.primary.withValues(alpha: .22)
                  : design.hairline,
            ),
            boxShadow: [
              if (glow)
                BoxShadow(
                  color: colors.primary.withValues(alpha: .18),
                  blurRadius: 14,
                ),
            ],
          ),
          child: Center(
            child: AnimatedSwitcher(
              duration: Motion.of(context, Motion.short),
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween(begin: .82, end: 1.0).animate(animation),
                  child: child,
                ),
              ),
              child: Icon(
                icon,
                key: ValueKey(icon),
                size: compact ? 16 : 18.5,
                color: ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CineSearchInput extends StatelessWidget {
  const CineSearchInput({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.onPaste,
    this.onSubmitted,
    this.borderRadius = _searchRadius,
    this.focusNode,
    this.autofocus = false,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback? onPaste;
  final ValueChanged<String>? onSubmitted;
  final BorderRadius borderRadius;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;

  static double heightOf(BuildContext context) {
    final design = AppDesign.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double lineHeight(TextStyle style) =>
        (scaler.scale(style.fontSize!) * style.height!).ceilToDouble();
    return math.max(
      kMinInteractiveDimension,
      math.max(lineHeight(design.cardTitle), lineHeight(design.body)) + 20,
    );
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: enabled,
      textInputAction: TextInputAction.search,
      style: design.cardTitle,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintMaxLines: 1,
        hintStyle: design.body.copyWith(color: design.textSecondary),
        filled: true,
        fillColor: design.surfaceElevated,
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        prefixIcon: const Icon(Icons.search_rounded, size: CineIconSize.md),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 38,
          minHeight: 40,
        ),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, child) =>
              value.text.isEmpty && onPaste != null
              ? IconButton(
                  tooltip: tr('粘贴'),
                  icon: const Icon(
                    Icons.content_paste_rounded,
                    size: CineIconSize.md,
                  ),
                  onPressed: enabled ? onPaste : null,
                )
              : Visibility(
                  visible: value.text.isNotEmpty,
                  maintainSize: true,
                  maintainState: true,
                  maintainAnimation: true,
                  child: child!,
                ),
          child: IconButton(
            style: IconButton.styleFrom(splashFactory: NoSplash.splashFactory),
            constraints: const BoxConstraints.tightFor(
              width: kMinInteractiveDimension,
              height: kMinInteractiveDimension,
            ),
            icon: Icon(
              Icons.close_rounded,
              size: CineIconSize.md,
              semanticLabel: tr('清除输入'),
            ),
            onPressed: !enabled
                ? null
                : () => clearSearchInput(
                    context,
                    controller,
                    focusNode,
                    onChanged,
                  ),
          ),
        ),
        suffixIconConstraints: const BoxConstraints(
          minHeight: kMinInteractiveDimension,
        ),
        border: OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: design.hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: design.hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: borderRadius,
          borderSide: BorderSide(color: colors.primary, width: 1.5),
        ),
      ),
    );
  }
}

class CineNotice extends StatelessWidget {
  const CineNotice({
    super.key,
    required this.message,
    this.icon = Icons.info_outline_rounded,
    this.warning = false,
  });

  final String message;
  final IconData icon;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final tint = warning ? design.danger : colors.primary;
    return CineGroupedCard(
      color: Color.alphaBlend(tint.withValues(alpha: .08), design.surfaceCard),
      padding: const EdgeInsets.all(CineSpace.spaceSM),
      child: Row(
        spacing: CineSpace.spaceXS,
        children: [
          ExcludeSemantics(
            child: Icon(icon, color: tint, size: CineIconSize.regular),
          ),
          Expanded(
            child: Text(
              message,
              style: design.meta.copyWith(color: design.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

class CineChoice<T> {
  const CineChoice(
    this.value,
    this.label, {
    this.translate = false,
    this.group = '',
  });

  final T value;
  final String label;
  final bool translate;
  final String group;
}

Future<T?> showCineChoices<T>(
  BuildContext context, {
  required String title,
  required List<CineChoice<T>> choices,
  required T selected,
  bool? searchable,
  String? searchHint,
}) => showGlassBottomSheet<T>(
  context: context,
  useRootNavigator: true,
  constraints: const BoxConstraints(maxWidth: AppLayoutWidth.readable),
  builder: (panel) => _CineChoicesPanel(
    title: title,
    choices: choices,
    selected: selected,
    searchable: searchable ?? choices.length > 16,
    searchHint: searchHint ?? tr('搜索分类'),
  ),
);

class _CineChoicesPanel<T> extends StatefulWidget {
  const _CineChoicesPanel({
    required this.title,
    required this.choices,
    required this.selected,
    required this.searchable,
    required this.searchHint,
  });
  final String title;
  final List<CineChoice<T>> choices;
  final T selected;
  final bool searchable;
  final String searchHint;
  @override
  State<_CineChoicesPanel<T>> createState() => _CineChoicesPanelState<T>();
}

class _CineChoicesPanelState<T> extends State<_CineChoicesPanel<T>> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final sections = <String, List<CineChoice<T>>>{};
    for (final choice in widget.choices) {
      if (_query.isNotEmpty &&
          !choice.label.toLowerCase().contains(_query) &&
          !choice.group.toLowerCase().contains(_query)) {
        continue;
      }
      sections.putIfAbsent(choice.group, () => []).add(choice);
    }
    final hasSelected = sections.values
        .expand((items) => items)
        .any((choice) => choice.value == widget.selected);
    final cellHeight = (MediaQuery.textScalerOf(context).scale(14) * 2.7 + 8)
        .clamp(kMinInteractiveDimension, double.infinity);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CineSpace.spaceXS,
        children: [
          CineSectionHeader(title: widget.title),
          if (widget.searchable)
            TextField(
              decoration: InputDecoration(
                labelText: widget.searchHint,
                prefixIcon: const Icon(Icons.search_rounded),
              ),
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
          if (sections.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(tr('没有匹配结果')),
            ),
          Flexible(
            child: LayoutBuilder(
              builder: (context, constraints) => CustomScrollView(
                primary: false,
                shrinkWrap: true,
                slivers: [
                  for (final section in sections.entries) ...[
                    if (section.key.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: CineSpace.spaceXS,
                          ),
                          child: Semantics(
                            header: true,
                            child: Text(
                              section.key,
                              style: AppDesign.of(context).sectionTitle,
                            ),
                          ),
                        ),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.only(bottom: CineSpace.spaceXS),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: (constraints.maxWidth / 118)
                              .floor()
                              .clamp(1, 5),
                          mainAxisExtent: cellHeight,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: section.value.length,
                        itemBuilder: (context, index) => _choice(
                          section.value[index],
                          autofocus:
                              section.value[index].value == widget.selected ||
                              !hasSelected &&
                                  section.key == sections.keys.first &&
                                  index == 0,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _choice(CineChoice<T> choice, {required bool autofocus}) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = choice.value == widget.selected;
    final style = design.cardTitle.copyWith(
      color: active ? colors.onPrimaryContainer : design.textPrimary,
    );
    Widget label(String text) => Text(
      text,
      style: style,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
    return CinePressable(
      expand: true,
      autofocus: autofocus,
      selected: active,
      mutuallyExclusive: true,
      haptic: CineHaptic.selection,
      onTap: () => Navigator.pop(context, choice.value),
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: CineSpace.spaceXS),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(CineRadius.radiusControl),
          border: Border.all(color: active ? colors.primary : design.hairline),
          color: active ? colors.primaryContainer : design.surfaceElevated,
        ),
        child: choice.translate
            ? TranslatedText(
                choice.label,
                placeholder: label(choice.label),
                builder: (text) => label('${choice.label} · $text'),
              )
            : label(choice.label),
      ),
    );
  }
}

class CineMenuItem extends StatelessWidget {
  const CineMenuItem({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.destructive = false,
    this.focusNode,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool destructive;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final ink = onPressed == null
        ? design.textSecondary.withValues(alpha: .55)
        : destructive
        ? design.danger
        : design.textPrimary;
    return CinePressable(
      expand: true,
      focusNode: focusNode,
      autofocus: autofocus,
      onTap: onPressed,
      semanticLabel: label,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          spacing: CineSpace.spaceSM,
          children: [
            Icon(icon, color: ink, size: 21),
            Expanded(
              child: Text(label, style: design.cardTitle.copyWith(color: ink)),
            ),
            Icon(Icons.chevron_right_rounded, color: ink, size: 17),
          ],
        ),
      ),
    );
  }
}

class CineMenuPanel extends StatelessWidget {
  const CineMenuPanel({
    super.key,
    required this.title,
    required this.header,
    required this.items,
  });

  final String title;
  final Widget header;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => Semantics(
    label: title,
    container: true,
    explicitChildNodes: true,
    child: SingleChildScrollView(
      padding: isCompactUi(context)
          ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
          : EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          header,
          CineGroupedCard(
            padding: const EdgeInsets.all(4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: items,
            ),
          ),
        ],
      ),
    ),
  );
}
