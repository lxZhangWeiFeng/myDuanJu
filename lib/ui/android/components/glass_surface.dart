import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../theme/android_design.dart';
import '../../theme/motion.dart';
import 'cine_pressable.dart';

const _sheetRadius = BorderRadius.vertical(
  top: Radius.circular(CineRadius.radiusXL),
);
const _dialogRadius = BorderRadius.all(Radius.circular(CineRadius.radiusLG));

class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.tierOverride,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(CineRadius.radiusMD),
    ),
    this.padding = EdgeInsets.zero,
    this.blurSigma = 18.0,
    this.backdropKey,
    this.playerStyle = false,
    this.strength = 1,
  }) : assert(blurSigma >= 0),
       assert(strength >= 0 && strength <= 1);

  final Widget child;
  final GlassTier? tierOverride;
  final BorderRadiusGeometry borderRadius;
  final EdgeInsetsGeometry padding;
  final double blurSigma;
  final BackdropKey? backdropKey;
  final bool playerStyle;
  final double strength;

  GlassTier _effectiveTier(
    BuildContext context,
    AndroidDesignExtension design,
  ) {
    if (playerStyle) {
      return design.glassTier == GlassTier.accessibleSolid ||
              MediaQuery.highContrastOf(context)
          ? GlassTier.accessibleSolid
          : GlassTier.tintedGlass;
    }
    if (!isAndroidUi(context) || MediaQuery.highContrastOf(context)) {
      return GlassTier.accessibleSolid;
    }
    if (tierOverride case final tier?
        when tier.index > design.glassTier.index) {
      return tier;
    }
    return design.glassTier;
  }

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final tier = _effectiveTier(context, design);
    if (playerStyle) return _surface(context, design, tier);
    return _RouteFrost(
      builder: (context, active) => _surface(
        context,
        design,
        !active && tier == GlassTier.fullFrost ? GlassTier.tintedGlass : tier,
      ),
    );
  }

  Widget _surface(
    BuildContext context,
    AndroidDesignExtension design,
    GlassTier tier,
  ) {
    final solid = tier == GlassTier.accessibleSolid;
    final radius = borderRadius.resolve(Directionality.maybeOf(context));
    final fill = playerStyle
        ? solid
              ? const Color(0xFF10131A)
              : design.playerGlassFill
        : switch (tier) {
            GlassTier.fullFrost => design.glassFill,
            GlassTier.tintedGlass => design.glassFillStrong,
            GlassTier.accessibleSolid => design.surfaceCard,
          };
    final rimTop = playerStyle
        ? solid
              ? const Color(0xFFB8C0D0)
              : design.playerGlassRim
        : solid
        ? design.textSecondary
        : design.glassRimTop;
    final rimBottom = solid
        ? rimTop
        : playerStyle
        ? rimTop.withValues(alpha: rimTop.a * 0.26)
        : design.glassRimBottom;
    Color shade(Color color) => color.withValues(alpha: color.a * strength);
    final sheen = Color.alphaBlend(
      const Color(0x09FFFFFF),
      fill.withValues(alpha: 1),
    ).withValues(alpha: fill.a);
    Widget background = DecoratedBox(
      decoration: BoxDecoration(
        color: solid ? Color.lerp(design.canvas, fill, strength) : null,
        gradient: solid
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, 0.65],
                colors: [shade(sheen), shade(fill)],
              ),
      ),
    );
    final sigma = blurSigma * strength;
    if (tier == GlassTier.fullFrost && sigma > 0) {
      final filter = ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
      background = backdropKey == null && BackdropGroup.of(context) != null
          ? BackdropFilter.grouped(filter: filter, child: background)
          : BackdropFilter(
              backdropGroupKey: backdropKey,
              filter: filter,
              child: background,
            );
    }
    final content = playerStyle
        ? DefaultTextStyle.merge(
            style: const TextStyle(color: Colors.white),
            child: IconTheme.merge(
              data: const IconThemeData(color: Colors.white),
              child: child,
            ),
          )
        : child;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          if (!solid && strength > 0)
            BoxShadow(
              color: shade(const Color(0x26000000)),
              blurRadius: 18,
              spreadRadius: -4,
              offset: const Offset(0, 7),
            ),
        ],
      ),
      child: CustomPaint(
        foregroundPainter: strength == 0
            ? null
            : _GlassRim(
                radius: radius,
                stroke: solid || playerStyle ? 1.0 : 0.85,
                top: solid ? rimTop : shade(rimTop),
                bottom: solid ? rimBottom : shade(rimBottom),
              ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              if (strength > 0)
                Positioned.fill(child: IgnorePointer(child: background)),
              Padding(
                key: const ValueKey('content'),
                padding: padding,
                child: content,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteFrost extends StatefulWidget {
  const _RouteFrost({required this.builder});

  final Widget Function(BuildContext, bool) builder;

  @override
  State<_RouteFrost> createState() => _RouteFrostState();
}

class _RouteFrostState extends State<_RouteFrost> {
  Animation<double>? _entrance;
  Animation<double>? _cover;
  bool _current = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _current = route?.isCurrent ?? true;
    if (_entrance == route?.animation && _cover == route?.secondaryAnimation) {
      return;
    }
    _unlisten();
    _entrance = route?.animation?..addStatusListener(_changed);
    _cover = route?.secondaryAnimation?..addStatusListener(_changed);
  }

  void _changed(AnimationStatus _) {
    if (mounted) setState(() {});
  }

  void _unlisten() {
    _entrance?.removeStatusListener(_changed);
    _cover?.removeStatusListener(_changed);
  }

  @override
  void dispose() {
    _unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _current &&
        (_entrance?.isCompleted ?? true) &&
        (_cover?.isDismissed ?? true),
  );
}

class _GlassRim extends CustomPainter {
  const _GlassRim({
    required this.radius,
    required this.stroke,
    required this.top,
    required this.bottom,
  });

  final BorderRadius radius;
  final double stroke;
  final Color top;
  final Color bottom;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.drawRRect(
      radius.toRRect(rect).deflate(stroke / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.82],
          colors: [top, bottom],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_GlassRim oldDelegate) =>
      radius != oldDelegate.radius ||
      stroke != oldDelegate.stroke ||
      top != oldDelegate.top ||
      bottom != oldDelegate.bottom;
}

Future<T?> showGlassBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = false,
  bool isScrollControlled = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool playerStyle = false,
  GlassTier? tierOverride,
  BoxConstraints? constraints,
  Color? barrierColor,
  RouteSettings? routeSettings,
}) => showModalBottomSheet<T>(
  context: context,
  useRootNavigator: useRootNavigator,
  useSafeArea: true,
  isScrollControlled: isScrollControlled,
  isDismissible: isDismissible,
  enableDrag: enableDrag,
  barrierColor: barrierColor,
  showDragHandle: false,
  elevation: 0,
  clipBehavior: Clip.none,
  backgroundColor: Colors.transparent,
  shape: const RoundedRectangleBorder(borderRadius: _sheetRadius),
  constraints: constraints,
  routeSettings: routeSettings,
  sheetAnimationStyle: Motion.reduced(context)
      ? AnimationStyle.noAnimation
      : null,
  builder: (context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: MediaQuery.removeViewInsets(
      context: context,
      removeBottom: true,
      child: GlassSurface(
        borderRadius: _sheetRadius,
        playerStyle: playerStyle,
        tierOverride: tierOverride,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (enableDrag) const _GlassSheetHandle(),
              Flexible(child: Builder(builder: builder)),
            ],
          ),
        ),
      ),
    ),
  ),
);

class _GlassSheetHandle extends StatelessWidget {
  const _GlassSheetHandle();

  @override
  Widget build(BuildContext context) => Center(
    child: CinePressable(
      semanticLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      haptic: CineHaptic.none,
      onTap: () => Navigator.maybePop(context),
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color:
              IconTheme.of(context).color ??
              AndroidDesign.of(context).textSecondary,
          borderRadius: BorderRadius.circular(CineRadius.radiusPill),
        ),
      ),
    ),
  );
}

class GlassDialog extends StatelessWidget {
  const GlassDialog({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(CineSpace.spaceXL),
    this.insetPadding = const EdgeInsets.symmetric(
      horizontal: CineSpace.spaceXL,
      vertical: CineSpace.spaceXL,
    ),
    this.tierOverride,
    this.playerStyle = false,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsets insetPadding;
  final GlassTier? tierOverride;
  final bool playerStyle;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    shape: const RoundedRectangleBorder(borderRadius: _dialogRadius),
    clipBehavior: Clip.none,
    elevation: 0,
    constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
    insetPadding: insetPadding,
    insetAnimationDuration: Motion.of(context, Motion.short),
    child: Semantics(
      label: semanticLabel,
      child: GlassSurface(
        borderRadius: _dialogRadius,
        padding: padding,
        tierOverride: tierOverride,
        playerStyle: playerStyle,
        child: child,
      ),
    ),
  );
}
