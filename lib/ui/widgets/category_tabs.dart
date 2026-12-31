import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'bar_button.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';

class CategoryTabs<T> extends StatefulWidget {
  const CategoryTabs({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.onShowAll,
    this.pager,
    this.secondary = false,
    this.showBottomBorder = true,
    this.showAllTooltip,
  });
  final List<ChoiceOption<T>> options;
  final T selected;
  final PageController? pager;
  final ValueChanged<T> onSelected;
  final void Function(BuildContext anchor)? onShowAll;
  final bool secondary;
  final bool showBottomBorder;
  final String? showAllTooltip;

  @override
  State<CategoryTabs<T>> createState() => _CategoryTabsState<T>();
}

class _CategoryTabsState<T> extends State<CategoryTabs<T>> {
  final _scroll = ScrollController();
  final _keys = <T, GlobalKey>{};
  final _row = GlobalKey();
  bool _overflows = false;
  bool _fadeLeft = false;
  bool _fadeRight = false;
  double? _viewportWidth;
  Rect? _indicator;
  bool _sliding = false;

  @override
  void initState() {
    super.initState();
    if (widget.secondary &&
        widget.options.firstOrNull?.value != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal(animate: false),
      );
    }
  }

  @override
  void didUpdateWidget(covariant CategoryTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal({bool animate = true, bool onlyIfNeeded = false}) {
    final context = _keys[widget.selected]?.currentContext;
    if (context == null || !mounted) return;
    if (onlyIfNeeded) {
      final tab = context.findRenderObject();
      final viewport = Scrollable.of(context).context.findRenderObject();
      if (tab is RenderBox && viewport is RenderBox) {
        final offset = tab.localToGlobal(Offset.zero, ancestor: viewport);
        if (offset.dx >= 0 &&
            offset.dx + tab.size.width <= viewport.size.width) {
          return;
        }
      }
    }
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: animate ? Motion.of(context, Motion.medium) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  void _measure(double inset) {
    if (!mounted || widget.secondary) return;
    final tab = _keys[widget.selected]?.currentContext?.findRenderObject();
    final row = _row.currentContext?.findRenderObject();
    if (tab is! RenderBox || row is! RenderBox || !tab.attached) return;
    final origin = tab.localToGlobal(Offset.zero, ancestor: row);
    final rect = Rect.fromLTWH(
      origin.dx + inset,
      0,
      tab.size.width - inset * 2,
      0,
    );
    if (rect == _indicator) return;
    setState(() {
      _sliding = _indicator != null;
      _indicator = rect;
    });
  }

  bool _metricsChanged(ScrollMetrics metrics, double availableWidth) {
    if (metrics.axis != Axis.horizontal) return false;
    final contentWidth = metrics.viewportDimension + metrics.maxScrollExtent;
    final overflows = contentWidth > availableWidth + 1;
    final resized =
        _viewportWidth != null && _viewportWidth != metrics.viewportDimension;
    _viewportWidth = metrics.viewportDimension;
    if (resized) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal(animate: false, onlyIfNeeded: true),
      );
    }
    final fadeLeft = overflows && metrics.pixels > 4;
    final fadeRight = overflows && metrics.pixels < metrics.maxScrollExtent - 4;
    if (overflows != _overflows ||
        fadeLeft != _fadeLeft ||
        fadeRight != _fadeRight) {
      setState(() {
        _overflows = overflows;
        _fadeLeft = fadeLeft;
        _fadeRight = fadeRight;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final colors = Theme.of(context).colorScheme;
    final (primaryHeight, fontSize, padding, fade) = switch (form) {
      FormFactor.phone => (48.0, 15.0, 12.0, 32.0),
      FormFactor.pad || FormFactor.window => (48.0, 14.0, 14.0, 40.0),
      FormFactor.television => (44.0, 16.0, 16.0, 48.0),
    };
    final television = form == FormFactor.television;
    final height = widget.secondary
        ? math.max(
            television ? primaryHeight : 44.0,
            MediaQuery.textScalerOf(context).scale(fontSize - 1) * 1.35 + 16,
          )
        : primaryHeight;
    _keys.removeWhere(
      (value, _) => !widget.options.any((option) => option.value == value),
    );
    if (!widget.secondary && widget.pager == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure(padding));
    }
    final indicator = _indicator;
    final showAll = switch (widget.onShowAll) {
      final onShowAll? when _overflows => Padding(
        padding: EdgeInsets.only(right: television ? 10 : 0),
        child: Builder(
          builder: (anchor) => widget.secondary
              ? FocusRing(
                  radius: 999,
                  child: IconButton(
                    icon: const Icon(Icons.grid_view_rounded, size: 19),
                    tooltip: widget.showAllTooltip ?? tr('全部分类'),
                    onPressed: () => onShowAll(anchor),
                    style: IconButton.styleFrom(
                      fixedSize: Size.square(height),
                      minimumSize: Size.square(height),
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.standard,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor: television
                          ? colors.surfaceContainerHigh
                          : null,
                      foregroundColor: television
                          ? colors.onSurface
                          : colors.onSurfaceVariant,
                    ),
                  ),
                )
              : BarButton(
                  icon: Icons.grid_view_rounded,
                  tooltip: widget.showAllTooltip ?? tr('全部分类'),
                  onPressed: () => onShowAll(anchor),
                ),
        ),
      ),
      _ => null,
    };
    return Container(
      height: height,
      decoration: widget.showBottomBorder
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.outlineVariant)),
            )
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            if (television) ?showAll,
            Expanded(
              child: Stack(
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: (notification) => _metricsChanged(
                      notification.metrics,
                      constraints.maxWidth,
                    ),
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (notification) => _metricsChanged(
                        notification.metrics,
                        constraints.maxWidth,
                      ),
                      child: SingleChildScrollView(
                        controller: _scroll,
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.only(
                          left: form == FormFactor.phone ? 4 : 0,
                        ),
                        child: Stack(
                          key: _row,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final option in widget.options)
                                  KeyedSubtree(
                                    key: _keys.putIfAbsent(
                                      option.value,
                                      GlobalKey.new,
                                    ),
                                    child: _Tab(
                                      label: option.label,
                                      selected: option.value == widget.selected,
                                      secondary: widget.secondary,
                                      fontSize: fontSize,
                                      padding: padding,
                                      onTap: () {
                                        if (option.value != widget.selected) {
                                          HapticFeedback.selectionClick();
                                        }
                                        widget.onSelected(option.value);
                                      },
                                    ),
                                  ),
                              ],
                            ),
                            if (widget.pager case final pager?
                                when !widget.secondary)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: CustomPaint(
                                    painter: _PagerIndicator(
                                      pager: pager,
                                      row: _row,
                                      tabs: [
                                        for (final option in widget.options)
                                          _keys[option.value]!,
                                      ],
                                      selected: widget.options.indexWhere(
                                        (option) =>
                                            option.value == widget.selected,
                                      ),
                                      inset: padding,
                                      color: colors.primary,
                                    ),
                                  ),
                                ),
                              )
                            else if (!widget.secondary && indicator != null)
                              AnimatedPositioned(
                                duration: _sliding
                                    ? Motion.of(context, Motion.medium)
                                    : Duration.zero,
                                curve: Motion.standard,
                                left: indicator.left,
                                width: indicator.width,
                                bottom: 0,
                                height: 3,
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.primary,
                                      borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(3),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_fadeLeft)
                    Positioned(
                      top: 0,
                      left: 0,
                      bottom: 0,
                      width: fade * 0.75,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                colors.surface,
                                colors.surface.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_fadeRight)
                    Positioned(
                      top: 0,
                      right: 0,
                      bottom: 0,
                      width: fade,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                colors.surface.withValues(alpha: 0),
                                colors.surface,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (!television) ?showAll,
          ],
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.label,
    required this.selected,
    required this.secondary,
    required this.fontSize,
    required this.padding,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final bool secondary;
  final double fontSize;
  final double padding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: secondary ? padding - 3 : padding,
        vertical: secondary ? 2 : 0,
      ),
      child: Center(
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(
            end: selected
                ? secondary
                      ? colors.primary
                      : colors.onSurface
                : colors.onSurfaceVariant,
          ),
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          builder: (context, color, _) => Text(
            label,
            style: TextStyle(
              fontSize: secondary ? fontSize - 1 : fontSize,
              height: secondary ? 1.35 : null,
              fontWeight: selected
                  ? secondary
                        ? FontWeight.w600
                        : FontWeight.w700
                  : FontWeight.w500,
              color: color,
            ),
          ),
        ),
      ),
    );
    if (secondary) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.short),
          curve: Motion.standard,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: selected
                ? colors.primary.withValues(alpha: 0.14)
                : Colors.transparent,
          ),
          child: content,
        ),
      );
    }
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: FocusRing(
        radius: 8,
        offset: -3,
        child: InkWell(
          onTap: onTap,
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: content,
        ),
      ),
    );
  }
}

class _PagerIndicator extends CustomPainter {
  _PagerIndicator({
    required this.pager,
    required this.row,
    required this.tabs,
    required this.selected,
    required this.inset,
    required this.color,
  }) : super(repaint: pager);
  final PageController pager;
  final GlobalKey row;
  final List<GlobalKey> tabs;
  final int selected;
  final double inset;
  final Color color;

  Rect? _rect(int index) {
    if (index < 0 || index >= tabs.length) return null;
    final tab = tabs[index].currentContext?.findRenderObject();
    final parent = row.currentContext?.findRenderObject();
    if (tab is! RenderBox || parent is! RenderBox || !tab.hasSize) return null;
    final origin = tab.localToGlobal(Offset.zero, ancestor: parent);
    return Rect.fromLTWH(origin.dx + inset, 0, tab.size.width - inset * 2, 0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final page =
        pager.hasClients &&
            pager.positions.length == 1 &&
            pager.position.hasContentDimensions
        ? pager.page ?? selected.toDouble()
        : selected.toDouble();
    final low = page.floor();
    final from = _rect(low);
    final to = _rect(low + 1) ?? from;
    if (from == null || to == null) return;
    final rect = Rect.lerp(from, to, page - low)!;
    final width = rect.width * 0.65;
    final left = rect.left + (rect.width - width) / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, size.height - 4.5, width, 3.5),
        const Radius.circular(999),
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_PagerIndicator oldDelegate) => true;
}
