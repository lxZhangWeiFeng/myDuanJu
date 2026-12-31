import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import 'cine_pressable.dart';
import 'glass_surface.dart';

const _segmentRadius = BorderRadius.all(Radius.circular(CineRadius.radiusLG));

TextStyle _compactLabel(AppDesignExtension design) =>
    design.meta.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600);

class CineGroupedCard extends StatelessWidget {
  const CineGroupedCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(CineSpace.spaceSM),
    this.color,
    this.borderColor,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(CineRadius.radiusCard),
    ),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadiusGeometry borderRadius;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final card = Material(
      color: color ?? design.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: BorderSide(
          color: borderColor ?? design.hairline,
          width: borderColor == null
              ? 1 / MediaQuery.devicePixelRatioOf(context)
              : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
    final brightness = Theme.of(context).brightness;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: brightness == Brightness.light
            ? [CineShadow.card(brightness)]
            : null,
      ),
      child: card,
    );
  }
}

class CineSectionHeader extends StatelessWidget {
  const CineSectionHeader({
    super.key,
    required this.title,
    this.count,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
  });

  final String title;
  final int? count;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final heading = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: CineSpace.spaceXS,
      runSpacing: CineSpace.spaceXXS,
      children: [
        Semantics(header: true, child: Text(title, style: design.sectionTitle)),
        if (count case final value?)
          CineBadge(label: '$value', semanticLabel: tr('数量：{0}', [value])),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        mainAxisSize: constraints.hasBoundedWidth
            ? MainAxisSize.max
            : MainAxisSize.min,
        spacing: CineSpace.spaceXS,
        children: [
          constraints.hasBoundedWidth ? Expanded(child: heading) : heading,
          if (actionLabel case final label?)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(
                  kMinInteractiveDimension,
                  constraints.maxWidth * 0.48,
                ),
              ),
              child: CineFilterPill(
                label: label,
                icon: actionIcon,
                onPressed: onAction,
              ),
            ),
        ],
      ),
    );
  }
}

enum CineBadgeTone {
  neutral,
  overlay,
  accent,
  vip,
  update,
  rankGold,
  rankSilver,
  rankBronze,
  source,
}

class CineBadge extends StatelessWidget {
  const CineBadge({
    super.key,
    required this.label,
    this.tone = CineBadgeTone.neutral,
    this.icon,
    this.semanticLabel,
  });

  final String label;
  final CineBadgeTone tone;
  final IconData? icon;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    const ink = Color(0xFF21140A);
    final (background, foreground) = switch (tone) {
      CineBadgeTone.overlay => (const Color(0xB80E1016), Colors.white),
      CineBadgeTone.neutral => (design.surfaceElevated, design.textPrimary),
      CineBadgeTone.accent => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      CineBadgeTone.vip => (design.vipGold, design.onVipGold),
      CineBadgeTone.update => (design.updateGreen, design.onUpdateGreen),
      CineBadgeTone.rankGold => (design.rankGold, ink),
      CineBadgeTone.rankSilver => (design.rankSilver, ink),
      CineBadgeTone.rankBronze => (design.rankBronze, ink),
      CineBadgeTone.source => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
    };
    final metallic = switch (tone) {
      CineBadgeTone.vip => design.onVipGold == Colors.black,
      CineBadgeTone.rankGold ||
      CineBadgeTone.rankSilver ||
      CineBadgeTone.rankBronze => true,
      _ => false,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.all(
          Radius.circular(CineRadius.radiusXS),
        ),
        color: background,
        gradient: metallic
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(background, Colors.white, 0.26)!,
                  background,
                ],
              )
            : null,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CineSpace.spaceXXS,
          children: [
            if (icon case final icon?)
              ExcludeSemantics(child: Icon(icon, size: 12, color: foreground)),
            Flexible(
              child: Text(
                label,
                semanticsLabel: semanticLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: design.micro.copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CineSegment<T> {
  const CineSegment({
    required this.value,
    required this.label,
    this.icon,
    this.enabled = true,
  });

  final T value;
  final String label;
  final IconData? icon;
  final bool enabled;
}

class CineSegmentedControl<T> extends StatelessWidget {
  const CineSegmentedControl({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final List<CineSegment<T>> segments;
  final T value;
  final ValueChanged<T>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (segments.isEmpty) return const SizedBox.shrink();
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final selected = segments.indexWhere((segment) => segment.value == value);
    final style = _compactLabel(design);
    final inheritedStyle = DefaultTextStyle.of(context).style.merge(style);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    var segmentWidth = 48.0;
    for (final segment in segments) {
      final width = TextPainter.computeWidth(
        text: TextSpan(text: segment.label, style: inheritedStyle),
        textDirection: direction,
        locale: locale,
        textScaler: scaler,
        maxLines: 1,
      );
      segmentWidth = math.max(
        segmentWidth,
        width.ceilToDouble() + 20 + (segment.icon == null ? 0 : 19),
      );
    }
    final minimumWidth = segmentWidth * segments.length + 6;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: semanticLabel,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.hasBoundedWidth
              ? math.max(constraints.maxWidth, minimumWidth)
              : minimumWidth;
          final track = SizedBox(
            width: width,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: design.surfaceElevated,
                borderRadius: BorderRadius.circular(CineRadius.radiusPanel),
                border: Border.all(color: design.hairline),
              ),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Stack(
                  children: [
                    if (selected >= 0)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedAlign(
                            alignment: AlignmentDirectional(
                              segments.length == 1
                                  ? 0
                                  : 2 * selected / (segments.length - 1) - 1,
                              0,
                            ),
                            duration: Motion.of(context, Motion.medium),
                            curve: Motion.standard,
                            child: FractionallySizedBox(
                              widthFactor: 1 / segments.length,
                              heightFactor: 1,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.brightness == Brightness.dark
                                      ? design.surfaceHover
                                      : design.surfaceCard,
                                  border: Border.all(color: design.hairline),
                                  borderRadius: _segmentRadius,
                                  boxShadow: [
                                    CineShadow.card(colors.brightness),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Row(
                      children: [
                        for (final segment in segments)
                          Expanded(
                            child: _segment(
                              segment,
                              segment.value == value,
                              style,
                              colors,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
          return constraints.hasBoundedWidth && width > constraints.maxWidth
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: track,
                )
              : track;
        },
      ),
    );
  }

  Widget _segment(
    CineSegment<T> segment,
    bool selected,
    TextStyle style,
    ColorScheme colors,
  ) {
    final onChanged = this.onChanged;
    final enabled = segment.enabled && onChanged != null;
    final ink = selected ? colors.primary : colors.onSurfaceVariant;
    return CinePressable(
      expand: true,
      borderRadius: _segmentRadius,
      minHeight: 48,
      minWidth: 48,
      selected: selected,
      mutuallyExclusive: true,
      haptic: CineHaptic.selection,
      onTap: enabled ? () => onChanged(segment.value) : null,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: _PillLabel(
            label: segment.label,
            maxLines: 1,
            icon: segment.icon,
            style: style.copyWith(
              color: enabled ? ink : ink.withValues(alpha: 0.55),
            ),
          ),
        ),
      ),
    );
  }
}

class CineFilterPill extends StatelessWidget {
  const CineFilterPill({
    super.key,
    this.autofocus = false,
    this.focusNode,
    required this.label,
    this.maxLines = 2,
    this.onPressed,
    this.selected,
    this.icon,
    this.trailingIcon,
    this.semanticLabel,
    this.semanticHint,
    this.onLongPress,
  });

  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final bool? selected;
  final IconData? icon;
  final IconData? trailingIcon;
  final String? semanticLabel;
  final String? semanticHint;
  final int maxLines;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = selected == true;
    final ink = active ? colors.onPrimary : design.textPrimary;
    return _CinePill(
      autofocus: autofocus,
      focusNode: focusNode,
      label: label,
      onPressed: onPressed,
      selected: selected,
      haptic: selected == null ? CineHaptic.light : CineHaptic.selection,
      onLongPress: onLongPress,
      icon: icon,
      trailingIcon: trailingIcon,
      maxLines: maxLines,
      semanticLabel: semanticLabel,
      semanticHint: semanticHint,
      color: active ? colors.primary : design.surfaceElevated,
      border: active ? null : Border.all(color: design.hairline),
      foreground: onPressed == null && onLongPress == null
          ? ink.withValues(alpha: 0.55)
          : ink,
    );
  }
}

class CineEmptyAction {
  const CineEmptyAction({
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
}

class CineEmptyState extends StatelessWidget {
  const CineEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.primaryAction,
    this.secondaryAction,
  });

  final IconData icon;
  final String title;
  final String description;
  final CineEmptyAction? primaryAction;
  final CineEmptyAction? secondaryAction;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppLayoutWidth.compactDialog,
        ),
        child: Padding(
          padding: const EdgeInsets.all(CineSpace.spaceXL),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        colors.primary.withValues(alpha: .20),
                        colors.primary.withValues(alpha: .09),
                        colors.primary.withValues(alpha: 0),
                      ],
                      stops: const [0, .62, 1],
                    ),
                  ),
                  child: Icon(icon, size: 38, color: colors.primary),
                ),
              ),
              const SizedBox(height: CineSpace.spaceMD),
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: design.sectionTitle,
                ),
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: CineSpace.spaceXS),
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: design.body.copyWith(color: design.textSecondary),
                ),
              ],
              if (primaryAction != null || secondaryAction != null) ...[
                const SizedBox(height: CineSpace.spaceLG),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: CineSpace.spaceXS,
                  runSpacing: CineSpace.spaceXS,
                  children: [
                    if (primaryAction case final action?)
                      FilledButton(
                        autofocus: true,
                        style: FilledButton.styleFrom(
                          shape: const StadiumBorder(),
                          minimumSize: const Size(
                            120,
                            kMinInteractiveDimension,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: CineSpace.spaceXL,
                            vertical: CineSpace.spaceSM,
                          ),
                        ),
                        onPressed: action.onPressed,
                        child: _PillLabel(
                          label: action.label,
                          icon: action.icon,
                          style: design.cardTitle.copyWith(
                            color: colors.onPrimary,
                          ),
                          maxLines: 2,
                        ),
                      ),
                    if (secondaryAction case final action?)
                      _CinePill(
                        autofocus: primaryAction == null,
                        label: action.label,
                        icon: action.icon,
                        onPressed: action.onPressed,
                        color: design.surfaceElevated,
                        border: Border.all(color: design.hairline),
                        foreground: design.textPrimary,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CinePill extends StatelessWidget {
  const _CinePill({
    this.autofocus = false,
    required this.label,
    required this.onPressed,
    required this.color,
    required this.foreground,
    this.maxLines = 2,
    this.haptic = CineHaptic.light,
    this.selected,
    this.icon,
    this.trailingIcon,
    this.semanticLabel,
    this.semanticHint,
    this.border,
    this.onLongPress,
    this.focusNode,
  });

  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final Color color;
  final Color foreground;
  final int maxLines;
  final CineHaptic haptic;
  final bool? selected;
  final IconData? icon;
  final IconData? trailingIcon;
  final String? semanticLabel;
  final String? semanticHint;
  final Border? border;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => CinePressable(
    autofocus: autofocus,
    focusNode: focusNode,
    minWidth: 48,
    minHeight: 48,
    onTap: onPressed,
    onLongPress: onLongPress,
    haptic: haptic,
    selected: selected,
    semanticLabel: semanticLabel,
    semanticHint: semanticHint,
    borderRadius: const BorderRadius.all(
      Radius.circular(CineRadius.radiusPill),
    ),
    child: Container(
      constraints: const BoxConstraints(minHeight: 34),
      decoration: BoxDecoration(
        color: color,
        border: border,
        borderRadius: BorderRadius.circular(CineRadius.radiusPill),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Align(
        widthFactor: 1,
        heightFactor: 1,
        child: _PillLabel(
          label: label,
          style: _compactLabel(
            AppDesign.of(context),
          ).copyWith(color: foreground),
          maxLines: maxLines,
          icon: icon,
          trailingIcon: trailingIcon,
        ),
      ),
    ),
  );
}

class _PillLabel extends StatelessWidget {
  const _PillLabel({
    required this.label,
    required this.style,
    required this.maxLines,
    this.icon,
    this.trailingIcon,
  });

  final String label;
  final TextStyle style;
  final int maxLines;
  final IconData? icon;
  final IconData? trailingIcon;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: CineSpace.spaceXXS,
    children: [
      if (icon case final icon?)
        ExcludeSemantics(child: Icon(icon, size: 14.5, color: style.color)),
      Flexible(
        child: Text(
          label,
          style: style,
          textAlign: TextAlign.center,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (trailingIcon case final icon?)
        ExcludeSemantics(child: Icon(icon, size: 14.5, color: style.color)),
    ],
  );
}

class CineGlassAppBar extends StatelessWidget implements PreferredSizeWidget {
  const CineGlassAppBar({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
    this.scrollOffset = 0,
    this.scrollOffsetListenable,
    this.transitionExtent = 36,
    this.toolbarHeight = 48,
    this.includeTopInset = true,
    this.tierOverride,
    this.backdropKey,
    this.overlayBrightness,
    this.bottom,
    this.horizontalPadding,
  }) : assert(transitionExtent > 0);

  final Widget title;
  final Widget? leading;
  final List<Widget> actions;
  final double scrollOffset;
  final ValueListenable<double>? scrollOffsetListenable;
  final double transitionExtent;
  final double toolbarHeight;
  final bool includeTopInset;
  final GlassTier? tierOverride;
  final BackdropKey? backdropKey;
  final Brightness? overlayBrightness;
  final PreferredSizeWidget? bottom;
  final double? horizontalPadding;

  @override
  Size get preferredSize =>
      Size.fromHeight(toolbarHeight + (bottom?.preferredSize.height ?? 0));

  Widget _glass(BuildContext context, double pixels, Widget? child) {
    final offset = (pixels / transitionExtent).clamp(0.0, 1.0);
    final strength = Motion.reduced(context)
        ? (offset > 0 ? 1.0 : 0.0)
        : Curves.easeOutCubic.transform(offset);
    final hairline = AppDesign.of(context).hairline;
    return GlassSurface(
      strength: strength,
      tierOverride: tierOverride,
      backdropKey: backdropKey,
      borderRadius: BorderRadius.zero,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: hairline.withValues(alpha: hairline.a * strength),
              width: 1 / MediaQuery.devicePixelRatioOf(context),
            ),
          ),
        ),
        child: child!,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final brightness = overlayBrightness ?? Theme.of(context).brightness;
    final content = SafeArea(
      top: includeTopInset,
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding ?? cinePageInset(context),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: toolbarHeight),
              child: Row(
                spacing: CineSpace.spaceXXS,
                children: [
                  ?leading,
                  Expanded(
                    child: DefaultTextStyle.merge(
                      style: design.pageTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      child: title,
                    ),
                  ),
                  ...actions,
                ],
              ),
            ),
          ),
          ?bottom,
        ],
      ),
    );
    final listenable = scrollOffsetListenable;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: brightness,
        statusBarIconBrightness: brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
      ),
      child: listenable == null
          ? _glass(context, scrollOffset, content)
          : ValueListenableBuilder<double>(
              valueListenable: listenable,
              builder: _glass,
              child: content,
            ),
    );
  }
}
