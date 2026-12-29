import 'package:flutter/material.dart';

import '../../app_language.dart';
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
        : Color.alphaBlend(tint.withValues(alpha: .20), design.surfaceCard);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(size * 9 / 32),
          border: Border.all(color: design.hairline),
          gradient: solid
              ? null
              : LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    fill,
                    Color.alphaBlend(tint.withValues(alpha: .08), fill),
                  ],
                ),
        ),
        child: Icon(
          icon,
          size: size * .53,
          color: solid
              ? colors.onSecondaryContainer
              : Color.lerp(design.textPrimary, tint, .28),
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
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = selected == true;
    final foreground = active
        ? colors.onPrimaryContainer
        : enabled
        ? design.textPrimary
        : design.textSecondary;
    final selectedColor = colors.primaryContainer;
    final radius = BorderRadius.circular(11);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          spacing: 10,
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
                    Text(
                      subtitle,
                      style: design.meta.copyWith(
                        color: active
                            ? colors.onPrimaryContainer
                            : design.textSecondary,
                      ),
                    ),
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
                border: Border.all(
                  color: active
                      ? colors.primary.withValues(alpha: .50)
                      : Colors.transparent,
                ),
                gradient:
                    active && design.glassTier != GlassTier.accessibleSolid
                    ? LinearGradient(
                        colors: [
                          selectedColor,
                          Color.alphaBlend(
                            colors.primary.withValues(alpha: .12),
                            selectedColor,
                          ),
                        ],
                      )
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
    body: (context, top, bottom, inset) => CineCollectionScroll(
      key: scrollKey == null ? null : PageStorageKey(scrollKey),
      top: top,
      bottom: bottom,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverToBoxAdapter(
            child: Align(
              alignment: AlignmentDirectional.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppLayoutWidth.settings,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: Builder(builder: content),
                ),
              ),
            ),
          ),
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
}) => showGlassBottomSheet<T>(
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
            child: ListView.separated(
              primary: false,
              shrinkWrap: true,
              itemCount: options.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (context, index) {
                final MapEntry(key: value, value: label) = options.entries
                    .elementAt(index);
                return CineSettingRow(
                  title: label,
                  subtitle: subtitles?[value],
                  selected: value == selected,
                  onTap: () => Navigator.pop(context, value),
                );
              },
            ),
          ),
        ],
      ),
    ),
  ),
);
