import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../theme/android_design.dart';
import '../../theme/motion.dart';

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
    this.blurSigma,
    this.backdropKey,
    this.playerStyle = false,
    this.strength = 1,
  }) : assert(blurSigma == null || blurSigma >= 0),
       assert(strength >= 0 && strength <= 1);

  final Widget child;
  final GlassTier? tierOverride;
  final BorderRadiusGeometry borderRadius;
  final EdgeInsetsGeometry padding;
  final double? blurSigma;
  final BackdropKey? backdropKey;
  final bool playerStyle;
  final double strength;

  GlassTier _effectiveTier(BuildContext context, AppDesignExtension design) {
    if (playerStyle) {
      return design.glassTier == GlassTier.accessibleSolid ||
              MediaQuery.highContrastOf(context)
          ? GlassTier.accessibleSolid
          : GlassTier.tintedGlass;
    }
    if ((AppScope.maybeOf(context)?.television ?? false) ||
        MediaQuery.highContrastOf(context)) {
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
    final design = AppDesign.of(context);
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

  Color _shade(Color color) => color.withValues(alpha: color.a * strength);

  Widget _background(
    BuildContext context,
    AppDesignExtension design,
    GlassTier tier,
  ) {
    final solid = tier == GlassTier.accessibleSolid;
    final frosted =
        !playerStyle && !solid && design.glassStyle == GlassStyle.frosted;
    final fill = playerStyle
        ? solid
              ? const Color(0xFF10131A)
              : design.playerGlassFill
        : switch (tier) {
            GlassTier.fullFrost => design.glassFill,
            GlassTier.tintedGlass => design.glassFillStrong,
            GlassTier.accessibleSolid => design.surfaceCard,
          };
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sheen = Color.alphaBlend(
      Color(
        dark || playerStyle
            ? 0x08FFFFFF
            : frosted
            ? 0x0CFFFFFF
            : 0x2BFFFFFF,
      ),
      fill,
    );
    Widget background = DecoratedBox(
      decoration: BoxDecoration(
        color: solid ? Color.lerp(design.canvas, fill, strength) : null,
        gradient: solid
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, frosted ? .85 : .55],
                colors: [_shade(sheen), _shade(fill)],
              ),
      ),
    );
    if (frosted) {
      background = CustomPaint(
        foregroundPainter: _FrostGrain((dark ? .042 : .032) * strength),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                _shade(const Color(0x10FFFFFF)),
                Colors.transparent,
                _shade(const Color(0x0C9CAECB)),
              ],
            ),
          ),
          child: background,
        ),
      );
    }
    final sigma =
        (frosted ? math.max(blurSigma ?? 20.0, 16.0) : blurSigma ?? 15.0) *
        strength;
    if (!playerStyle && tier == GlassTier.fullFrost && sigma >= 0.5) {
      final filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
      final blur = backdropKey == null && BackdropGroup.of(context) != null
          ? BackdropFilter.grouped(filter: filter, child: background)
          : BackdropFilter(
              backdropGroupKey: backdropKey,
              filter: filter,
              child: background,
            );
      return RepaintBoundary(child: ClipRect(child: blur));
    }
    return background;
  }

  Widget _surface(
    BuildContext context,
    AppDesignExtension design,
    GlassTier tier,
  ) {
    final visible = strength > .01;
    final solid = tier == GlassTier.accessibleSolid;
    final radius = borderRadius.resolve(Directionality.maybeOf(context));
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
    final background = visible
        ? _background(context, design, tier)
        : const SizedBox.shrink();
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
          if (!solid && visible)
            BoxShadow(
              color: _shade(const Color(0x26000000)),
              blurRadius: 18,
              spreadRadius: -4,
              offset: const Offset(0, 7),
            ),
        ],
      ),
      child: CustomPaint(
        foregroundPainter: !visible
            ? null
            : _GlassRim(
                radius: radius,
                stroke: solid || playerStyle ? 1.0 : 0.85,
                top: solid ? rimTop : _shade(rimTop),
                bottom: solid ? rimBottom : _shade(rimBottom),
              ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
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

final _grainShader = _createGrainShader();

ValueNotifier<ui.ImageShader?> _createGrainShader() {
  const side = 64;
  final shader = ValueNotifier<ui.ImageShader?>(null);
  final pixels = Uint8List(side * side * 4);
  var seed = 0x47A55;
  for (var i = 0; i < pixels.length; i += 4) {
    seed = (1664525 * seed + 1013904223) & 0xFFFFFFFF;
    final grey = seed >> 24;
    pixels[i] = pixels[i + 1] = pixels[i + 2] = grey;
    pixels[i + 3] = 255;
  }
  ui.decodeImageFromPixels(pixels, side, side, ui.PixelFormat.rgba8888, (
    image,
  ) {
    shader.value = ui.ImageShader(
      image,
      TileMode.repeated,
      TileMode.repeated,
      Matrix4.diagonal3Values(.65, .65, 1).storage,
      filterQuality: FilterQuality.none,
    );
    image.dispose();
  });
  return shader;
}

class _FrostGrain extends CustomPainter {
  _FrostGrain(this.opacity) : super(repaint: _grainShader);

  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final shader = _grainShader.value;
    if (shader == null || size.isEmpty) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = shader
        ..color = Colors.white.withValues(alpha: opacity),
    );
  }

  @override
  bool shouldRepaint(_FrostGrain oldDelegate) => oldDelegate.opacity != opacity;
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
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
    (ModalRoute.isCurrentOf(context) ?? true) &&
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
  ThemeData? theme,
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
  builder: (context) {
    final sheet = Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: GlassSurface(
          borderRadius: _sheetRadius,
          playerStyle: playerStyle,
          tierOverride: tierOverride == GlassTier.accessibleSolid
              ? tierOverride
              : GlassTier.tintedGlass,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (enableDrag)
                  const _GlassSheetHandle()
                else
                  const SizedBox(height: 16),
                Flexible(child: Builder(builder: builder)),
              ],
            ),
          ),
        ),
      ),
    );
    return theme == null ? sheet : Theme(data: theme, child: sheet);
  },
);

class _GlassSheetHandle extends StatelessWidget {
  const _GlassSheetHandle();

  @override
  Widget build(BuildContext context) {
    void close() => Navigator.maybePop(context);

    return Center(
      child: Semantics(
        button: true,
        label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
        onTap: close,
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onTap: close,
          child: SizedBox(
            width: 80,
            height: kMinInteractiveDimension,
            child: Center(
              child: Container(
                width: 34,
                height: 3.5,
                decoration: BoxDecoration(
                  color: AppDesign.of(
                    context,
                  ).textSecondary.withValues(alpha: .36),
                  borderRadius: BorderRadius.circular(CineRadius.radiusPill),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class GlassDialog extends StatelessWidget {
  const GlassDialog({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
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
        tierOverride: tierOverride == GlassTier.accessibleSolid
            ? tierOverride
            : GlassTier.tintedGlass,
        playerStyle: playerStyle,
        child: child,
      ),
    ),
  );
}
