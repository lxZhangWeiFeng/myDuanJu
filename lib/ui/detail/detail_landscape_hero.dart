import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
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
    required double statusBarHeight,
    required this.toolbarHeight,
    required this.titleHeight,
  }) : height = math.min(
         width / ratio.clamp(1.18, 2.4),
         math.max(
           120.0,
           (screenHeight - statusBarHeight - toolbarHeight) * .46,
         ),
       );

  final double height;
  final double toolbarHeight;
  final double titleHeight;

  static bool supportsViewport(double width, double height) =>
      height >= 480 && width < 660 && width <= height;

  static const titleGap = 12.0;

  static double measureTitleHeight(
    BuildContext context,
    String title,
    TextStyle style, {
    required double width,
    required int maxLines,
  }) {
    final textStyle =
        Theme.of(context).textTheme.bodyMedium?.merge(style) ?? style;
    final painter = TextPainter(
      text: TextSpan(
        text: title,
        style: MediaQuery.boldTextOf(context)
            ? textStyle.copyWith(fontWeight: FontWeight.bold)
            : textStyle,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: math.max(0.0, width));
    final height = painter.height;
    painter.dispose();
    return height;
  }

  double toolbarProgress(double pixels) =>
      pixels >= height + titleGap + titleHeight ? 1 : 0;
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
                    fit: BoxFit.contain,
                    smartFill: true,
                    adaptiveDecode: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Widget artwork(BuildContext context, double pixels, Widget? image) {
      if (pixels < 0) {
        final zoom = (-pixels * .35 / math.max(1.0, layout.height)).clamp(
          0.0,
          .08,
        );
        return Transform.scale(scale: 1 + zoom, child: image);
      }
      return Transform.translate(offset: Offset(0, pixels * .30), child: image);
    }

    return ColoredBox(
      color: canvas,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DetailLandscapeLayout.titleGap,
        children: [
          SafeArea(
            top: false,
            bottom: false,
            child: SizedBox(
              height: layout.height,
              child: ClipRect(
                child: Motion.reduced(context)
                    ? image
                    : _DetailScrollValue(
                        scroll: scroll,
                        project: (pixels) => math.min(pixels, layout.height),
                        builder: artwork,
                        child: image,
                      ),
              ),
            ),
          ),
          title,
        ],
      ),
    );
  }
}

class DetailLandscapeToolbar extends StatelessWidget
    implements PreferredSizeWidget {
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
  final Widget leading;
  final List<Widget> actions;
  final double inset;
  final bool android;

  @override
  Size get preferredSize => Size.fromHeight(layout.toolbarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final design = android ? AndroidDesign.of(context) : null;
    return AppBar(
      toolbarHeight: layout.toolbarHeight,
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      leadingWidth: inset + (android ? 40 : 48),
      leading: Padding(
        padding: EdgeInsetsDirectional.only(start: inset),
        child: Center(child: leading),
      ),
      titleSpacing: android ? CineSpace.spaceXXS : 8,
      titleTextStyle: design?.pageTitle ?? theme.textTheme.titleMedium,
      title: _DetailScrollValue(
        scroll: scroll,
        project: layout.toolbarProgress,
        builder: (context, progress, _) => AnimatedSwitcher(
          duration: Motion.of(context, Motion.short),
          layoutBuilder: (currentChild, previousChildren) => Stack(
            alignment: AlignmentDirectional.centerStart,
            children: [...previousChildren, ?currentChild],
          ),
          child: Text(
            progress == 0 ? tr('详情') : title,
            key: ValueKey(progress),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      actionsPadding: EdgeInsetsDirectional.only(end: inset),
      actions: android && actions.isNotEmpty
          ? [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: CineSpace.spaceXXS,
                children: actions,
              ),
            ]
          : actions,
      flexibleSpace: _DetailScrollValue(
        scroll: scroll,
        project: (pixels) => pixels > 4 ? 1 : 0,
        builder: (context, progress, _) => Align(
          alignment: Alignment.bottomCenter,
          child: Divider(
            height: .75,
            thickness: .75,
            color: progress == 0
                ? Colors.transparent
                : design?.hairline ?? colors.outlineVariant,
          ),
        ),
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
