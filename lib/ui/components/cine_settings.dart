import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import 'cine_cards.dart';
import 'cine_collection.dart';
import 'cine_pressable.dart';
import 'glass_surface.dart';

class CineSettingIcon extends StatelessWidget {
  const CineSettingIcon(this.icon, {super.key, this.accent, this.size = 32});
  final IconData icon;
  final Color? accent;
  final double size;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final solid = design.glassTier == GlassTier.accessibleSolid;
    final tint = accent ?? colors.primary;
    final fill = solid
        ? colors.secondaryContainer
        : Color.alphaBlend(tint.withValues(alpha: .12), design.surfaceCard);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(size * .32),
        ),
        child: Icon(
          icon,
          size: size * .53,
          color: solid
              ? colors.onSecondaryContainer
              : Color.lerp(design.textPrimary, tint, .76),
        ),
      ),
    );
  }
}

class CineSettingRow extends StatelessWidget {
  const CineSettingRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.accent,
    this.value,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.autofocus = false,
    this.selected,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? accent;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final bool autofocus;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = selected == true;
    final foreground = active
        ? colors.primary
        : enabled
        ? design.textPrimary
        : design.textSecondary;
    final selectedColor = Color.alphaBlend(
      colors.primary.withValues(alpha: .12),
      design.surfaceCard,
    );
    final radius = BorderRadius.circular(CineRadius.radiusControl);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CineSpace.spaceMD,
          vertical: 10,
        ),
        child: Row(
          spacing: CineSpace.spaceSM,
          children: [
            if (icon case final icon?) CineSettingIcon(icon, accent: accent),
            Expanded(
              flex: 3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Text(
                    title,
                    style: design.cardTitle.copyWith(color: foreground),
                  ),
                  if (subtitle case final subtitle?)
                    Text(subtitle, style: design.meta),
                ],
              ),
            ),
            if (trailing case final trailing?)
              trailing
            else ...[
              if (value case final value?)
                Expanded(
                  flex: 2,
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    style: design.meta.copyWith(
                      color: active ? foreground : design.textSecondary,
                    ),
                  ),
                ),
              if (onTap != null && (selected == null || active))
                ExcludeSemantics(
                  child: Icon(
                    active ? Icons.check_rounded : Icons.chevron_right_rounded,
                    size: CineIconSize.regular,
                    color: active ? foreground : design.textSecondary,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
    if (onTap == null) return Semantics(enabled: enabled, child: content);
    return CinePressable(
      expand: true,
      autofocus: autofocus,
      borderRadius: radius,
      onTap: enabled ? onTap : null,
      selected: selected,
      mutuallyExclusive: selected != null,
      haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
      child: selected == null
          ? content
          : AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              decoration: BoxDecoration(
                borderRadius: radius,
                color: active ? selectedColor : Colors.transparent,
                border: active && design.glassTier == GlassTier.accessibleSolid
                    ? Border.all(color: colors.primary, width: 2)
                    : null,
              ),
              child: content,
            ),
    );
  }
}

class CinePasswordField extends StatefulWidget {
  const CinePasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.enabled = true,
    this.autofocus = false,
    this.onSubmitted,
    this.textInputAction,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction? textInputAction;

  @override
  State<CinePasswordField> createState() => _CinePasswordFieldState();
}

class _CinePasswordFieldState extends State<CinePasswordField> {
  bool _visible = false;

  @override
  void didUpdateWidget(CinePasswordField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || oldWidget.controller != widget.controller) {
      _visible = false;
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    enabled: widget.enabled,
    autofocus: widget.autofocus,
    onSubmitted: widget.onSubmitted,
    textInputAction: widget.textInputAction,
    keyboardType: TextInputType.visiblePassword,
    obscureText: !_visible,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    smartQuotesType: SmartQuotesType.disabled,
    smartDashesType: SmartDashesType.disabled,
    decoration:
        cineFieldDecoration(
          context,
          label: widget.label,
          icon: Icons.lock_outline_rounded,
        ).copyWith(
          suffixIcon: IconButton(
            tooltip: _visible ? tr('隐藏密码') : tr('显示密码'),
            icon: Icon(
              _visible
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
            ),
            onPressed: widget.enabled
                ? () => setState(() => _visible = !_visible)
                : null,
          ),
        ),
  );
}

class CineSettingsPane extends StatelessWidget {
  const CineSettingsPane({
    super.key,
    required this.title,
    required this.content,
    this.back = true,
    this.scrollKey,
  });
  final String title;
  final WidgetBuilder content;
  final bool back;
  final Object? scrollKey;

  @override
  Widget build(BuildContext context) => CinePageFrame(
    title: title,
    back: back,
    scrollKey: scrollKey,
    maxContentWidth: AppLayoutWidth.settings,
    body: (context, top, bottom, inset) => CineCollectionScroll(
      key: scrollKey == null ? null : PageStorageKey(scrollKey),
      top: top,
      bottom: bottom,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverToBoxAdapter(child: Builder(builder: content)),
        ),
      ],
    ),
  );
}

Future<T?> showCineOptions<T>(
  BuildContext context, {
  required String title,
  required Map<T, String> options,
  Map<T, String>? subtitles,
  required T? selected,
}) {
  Widget rows(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      for (final MapEntry(key: value, value: label) in options.entries)
        CineSettingRow(
          title: label,
          subtitle: subtitles?[value],
          selected: value == selected,
          autofocus: value == selected,
          onTap: () => Navigator.pop(context, value),
        ),
    ],
  );
  if (desktopPlatform || !isCompactUi(context)) {
    return showDialog<T>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (context) => CineDialogPanel(title: title, body: rows(context)),
    );
  }
  return showGlassBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .72,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: CineSectionHeader(title: title),
            ),
            Flexible(
              child: SingleChildScrollView(
                primary: false,
                child: rows(context),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
