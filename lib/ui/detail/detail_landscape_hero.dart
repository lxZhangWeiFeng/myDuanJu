import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../android/components/cine_cards.dart';
import '../theme/android_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/cover_viewer.dart';
import '../widgets/focus_ring.dart';

class DetailLandscapeLayout {
  DetailLandscapeLayout({
    required double width,
    required double screenHeight,
    required double ratio,
    required this.statusBarHeight,
    required this.toolbarHeight,
  }) : height = (width / ratio.clamp(1.35, 2.0)).clamp(
         math.min(210 + statusBarHeight, screenHeight * .44),
         screenHeight * .44,
       );

  final double height;
  final double statusBarHeight;
  final double toolbarHeight;

  static bool supportsViewport(double width, double height) =>
      height >= 480 && width < 660 && width <= height;

  double get toolbarBottom => statusBarHeight + toolbarHeight;
  double get titleTop => math.max(
    toolbarBottom + 8,
    height - (height - toolbarBottom - 12).clamp(0.0, 20.0),
  );

  double toolbarProgress(double pixels) {
    final end = math.max(1.0, height - toolbarBottom);
    final start = math.max(0.0, end - 80);
    return ((pixels - start) / (end - start)).clamp(0.0, 1.0);
  }
}

class DetailLandscapeHero extends StatelessWidget {
  const DetailLandscapeHero({
    super.key,
    required this.drama,
    required this.layout,
    required this.scroll,
    required this.canvas,
    required this.heroTag,
    required this.title,
  });

  final Drama drama;
  final DetailLandscapeLayout layout;
  final ScrollController scroll;
  final Color canvas;
  final String heroTag;
  final Widget title;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final label = tr('查看高清封面');
    final image = RepaintBoundary(
      child: FocusRing(
        radius: 0,
        offset: -3,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Semantics(
            container: true,
            button: true,
            label: label,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => showCoverViewer(context, drama, heroTag: heroTag),
                child: Hero(
                  tag: heroTag,
                  child: DramaCover(
                    drama: drama,
                    radius: 0,
                    details: false,
                    alignment: const Alignment(0, -.15),
                    measureAspect: true,
                    adaptiveDecode: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final upperFade = IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, .56, 1],
            colors: [
              highContrast ? const Color(0xB3000000) : const Color(0x7A000000),
              highContrast ? const Color(0x65000000) : const Color(0x28000000),
              Colors.transparent,
            ],
          ),
        ),
      ),
    );
    final lowerFade = IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, .23, .53, .78, 1],
            colors: [
              canvas.withValues(alpha: 0),
              canvas.withValues(alpha: highContrast ? .24 : .10),
              canvas.withValues(alpha: highContrast ? .72 : .46),
              canvas.withValues(alpha: highContrast ? .98 : .91),
              canvas,
            ],
          ),
        ),
      ),
    );
    Widget artwork(BuildContext context, double pixels, Widget? image) {
      final shift = math.max(0, pixels) * .30;
      final cover = ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Transform.translate(offset: Offset(0, shift), child: image),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: math.min(layout.height, layout.statusBarHeight + 64),
              child: upperFade,
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: layout.height * .42,
              child: lowerFade,
            ),
          ],
        ),
      );
      final pull = math.min(0.0, pixels);
      return Transform.translate(
        offset: Offset(0, pull),
        child: Transform.scale(
          scale: 1 + (-pull / math.max(1, layout.height)).clamp(0.0, .18),
          alignment: Alignment.topCenter,
          child: cover,
        ),
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: layout.height),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: layout.height,
            child: Motion.reduced(context)
                ? artwork(context, 0, image)
                : _DetailScrollValue(
                    scroll: scroll,
                    project: (pixels) => math.min(pixels, layout.height),
                    builder: artwork,
                    child: image,
                  ),
          ),
          Padding(
            padding: EdgeInsets.only(top: layout.titleTop),
            child: title,
          ),
        ],
      ),
    );
  }
}

typedef DetailToolbarAction = ({
  IconData icon,
  String label,
  VoidCallback? onPressed,
});

class DetailLandscapeToolbar extends StatelessWidget {
  const DetailLandscapeToolbar({
    super.key,
    required this.layout,
    required this.scroll,
    required this.title,
    required this.leading,
    required this.actions,
    required this.inset,
    this.android = false,
  });

  final DetailLandscapeLayout layout;
  final ScrollController scroll;
  final String title;
  final DetailToolbarAction leading;
  final List<DetailToolbarAction> actions;
  final double inset;
  final bool android;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final design = android ? AndroidDesign.of(context) : null;
    final highContrast = MediaQuery.highContrastOf(context);
    final reduced = Motion.reduced(context);
    return RepaintBoundary(
      child: _DetailScrollValue(
        scroll: scroll,
        project: (pixels) {
          final progress = layout.toolbarProgress(pixels);
          return reduced ? (progress >= .5 ? 1 : 0) : progress;
        },
        builder: (context, progress, _) {
          final fade = Curves.easeOutCubic.transform(progress);
          final brightness = fade < .78 ? Brightness.dark : theme.brightness;
          final foreground = Color.lerp(
            Colors.white,
            design?.textPrimary ?? colors.onSurface,
            fade,
          )!;
          final buttonFill = Color.lerp(
            highContrast ? const Color(0xE6000000) : const Color(0x76000000),
            design?.surfaceElevated ?? Colors.transparent,
            fade,
          )!;
          final buttonBorder = Color.lerp(
            const Color(0x44FFFFFF),
            design?.hairline ?? Colors.transparent,
            fade,
          )!;
          Widget action(DetailToolbarAction action) => FocusRing(
            radius: 24,
            child: IconButton(
              tooltip: action.label,
              onPressed: action.onPressed,
              icon: Icon(action.icon, size: 21),
              style: IconButton.styleFrom(
                minimumSize: const Size.square(44),
                backgroundColor: buttonFill,
                disabledBackgroundColor: buttonFill,
                foregroundColor: foreground,
                disabledForegroundColor: foreground.withValues(alpha: .45),
                side: BorderSide(color: buttonBorder, width: .7),
              ),
            ),
          );
          final headline = ExcludeSemantics(
            excluding: progress < .5,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (design?.pageTitle ?? theme.textTheme.titleMedium)
                  ?.copyWith(
                    color: (design?.textPrimary ?? colors.onSurface).withValues(
                      alpha: fade,
                    ),
                  ),
            ),
          );
          final back = action(leading);
          final buttons = actions.map(action).toList(growable: false);
          if (android) {
            return CineGlassAppBar(
              title: headline,
              leading: back,
              actions: buttons,
              horizontalPadding: inset,
              toolbarHeight: layout.toolbarHeight,
              scrollOffset: 36 * progress,
              tierOverride: highContrast
                  ? GlassTier.accessibleSolid
                  : GlassTier.tintedGlass,
              overlayBrightness: brightness,
            );
          }
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarBrightness: brightness,
              statusBarIconBrightness: brightness == Brightness.dark
                  ? Brightness.light
                  : Brightness.dark,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainer.withValues(alpha: fade),
                border: fade > 0
                    ? Border(
                        bottom: BorderSide(
                          color: colors.outlineVariant.withValues(
                            alpha: fade * .45,
                          ),
                          width: .5,
                        ),
                      )
                    : null,
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: layout.toolbarHeight,
                    ),
                    child: Row(
                      spacing: 4,
                      children: [
                        back,
                        Expanded(child: headline),
                        ...buttons,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DetailScrollValue extends StatefulWidget {
  const _DetailScrollValue({
    required this.scroll,
    required this.project,
    required this.builder,
    this.child,
  });
  final ScrollController scroll;
  final double Function(double pixels) project;
  final ValueWidgetBuilder<double> builder;
  final Widget? child;

  @override
  State<_DetailScrollValue> createState() => _DetailScrollValueState();
}

class _DetailScrollValueState extends State<_DetailScrollValue> {
  late double _value = _read();

  double _read() => widget.project(
    widget.scroll.positions.length == 1 ? widget.scroll.offset : 0,
  );

  void _update() {
    final next = _read();
    if (next != _value) setState(() => _value = next);
  }

  @override
  void initState() {
    super.initState();
    widget.scroll.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _update();
    });
  }

  @override
  void didUpdateWidget(covariant _DetailScrollValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_update);
      widget.scroll.addListener(_update);
    }
    _value = _read();
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_update);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}
