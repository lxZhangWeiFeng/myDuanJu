import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../shell/shell_metrics.dart';
import '../widgets/focus_ring.dart';
import 'cine_browse.dart';
import 'cine_cards.dart';
import 'cine_pressable.dart';
import 'glass_surface.dart';

class CinePageFrame extends StatefulWidget {
  const CinePageFrame({
    super.key,
    required this.title,
    required this.body,
    this.count,
    this.back = false,
    this.actions = const [],
    this.search,
    this.searchHint,
    this.ribbon,
    this.batch,
    this.busy = false,
    this.footer,
    this.scrollKey,
    this.maxContentWidth = AppLayoutWidth.wideGrid,
  });

  final String title;
  final int? count;
  final bool back;
  final List<Widget> actions;
  final Widget Function(
    BuildContext context,
    double top,
    double bottom,
    double inset,
  )
  body;
  final TextEditingController? search;
  final String? searchHint;
  final Widget? ribbon;
  final CineBatchBar? batch;
  final bool busy;
  final Widget? footer;
  final Object? scrollKey;
  final double? maxContentWidth;

  @override
  State<CinePageFrame> createState() => _CinePageFrameState();
}

class _CinePageFrameState extends State<CinePageFrame> {
  final _offset = ValueNotifier<double>(0);
  final _offsets = <Object?, double>{};
  bool _searching = false;

  @override
  void didUpdateWidget(CinePageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.search == null) _searching = false;
    if (widget.scrollKey != oldWidget.scrollKey) {
      _offset.value = _offsets[widget.scrollKey] ?? 0;
    }
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  bool get _searchOpen =>
      _searching || (widget.search?.text.isNotEmpty ?? false);

  void _search() {
    final close = _searchOpen;
    if (close) {
      FocusManager.instance.primaryFocus?.unfocus();
      widget.search?.clear();
    }
    setState(() => _searching = !close);
  }

  void _sync(ScrollMetrics metrics) {
    if (metrics.axis == Axis.vertical) {
      final offset = (metrics.pixels - metrics.minScrollExtent).clamp(
        0.0,
        36.0,
      );
      _offsets[widget.scrollKey] = offset;
      _offset.value = offset;
    }
  }

  @override
  Widget build(BuildContext context) {
    final clearance = ShellMetrics.bottomClearanceOf(context);
    return Scaffold(
      backgroundColor: AppDesign.of(context).canvas,
      extendBody: widget.footer != null,
      bottomNavigationBar: widget.footer,
      body: LayoutBuilder(
        builder: (context, constraints) =>
            _framedBody(context, constraints, clearance),
      ),
    );
  }

  Widget _framedBody(
    BuildContext context,
    BoxConstraints constraints,
    double clearance,
  ) {
    final inset = cinePageInset(context);
    final maxContentWidth = widget.maxContentWidth;
    final contentInset = maxContentWidth == null
        ? inset
        : math.max(inset, (constraints.maxWidth - maxContentWidth) / 2);
    final design = AppDesign.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final compact =
        isCompactUi(context) || AppBreakpoints.isCompact(constraints.maxWidth);
    final ribbon = widget.ribbon;
    final ribbonHeight = ribbon == null
        ? 0.0
        : math.max(58.0, (scale.scale(12.5) * 1.35).ceilToDouble() + 22);
    final search = widget.search;
    final toolCount = widget.actions.length + (widget.back ? 1 : 0);
    final toolWidth =
        toolCount * (kMinInteractiveDimension + CineSpace.spaceXXS);
    final available =
        constraints.maxWidth -
        MediaQuery.paddingOf(context).horizontal -
        contentInset * 2;
    final inlineSearch =
        search != null && !compact && available - toolWidth >= 280;
    if (inlineSearch) {
      _searching = false;
    } else if (search != null && search.text.isNotEmpty) {
      _searching = true;
    }
    final toolbar = math.max(
      inlineSearch
          ? CineSearchInput.heightOf(context)
          : kMinInteractiveDimension,
      (scale.scale(design.pageTitle.fontSize!) * design.pageTitle.height!)
              .ceilToDouble() +
          12,
    );
    final searchOpen = !inlineSearch && search != null && _searchOpen;
    final searchHeight = searchOpen
        ? CineSearchInput.heightOf(context) + 6
        : 0.0;
    final bottomHeight = ribbonHeight + searchHeight + (widget.busy ? 3 : 0);
    final top = MediaQuery.paddingOf(context).top + toolbar + bottomHeight;
    final footerHeight = widget.footer == null
        ? 0.0
        : MediaQuery.paddingOf(context).bottom;
    final batchBottom = footerHeight > 0
        ? footerHeight + CineDockSizes.betweenGap
        : clearance;
    final batch = widget.batch;
    final batchSpace = batch == null
        ? 0.0
        : CineBatchBar.heightOf(context) + 10;
    final listBottom =
        (footerHeight > 0 ? footerHeight + CineSpace.spaceMD : clearance) +
        batchSpace;
    return Stack(
      fit: StackFit.expand,
      children: [
        SafeArea(
          top: false,
          bottom: false,
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) {
              _sync(event.metrics);
              return false;
            },
            child: NotificationListener<ScrollNotification>(
              onNotification: (event) {
                _sync(event.metrics);
                return false;
              },
              child: widget.body(context, top, listBottom, contentInset),
            ),
          ),
        ),
        PositionedDirectional(
          top: 0,
          start: 0,
          end: 0,
          child: CineGlassAppBar(
            leading: widget.back ? const CineBackAction() : null,
            title: Semantics(
              header: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Flexible(
                    child: Text(
                      widget.title,
                      style: design.pageTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.count case final count?)
                    Flexible(
                      child: CineBadge(
                        label: '$count',
                        semanticLabel: tr('数量：{0}', [count]),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              if (search != null && !inlineSearch)
                CineRoundAction(
                  icon: searchOpen ? Icons.close_rounded : Icons.search_rounded,
                  label: searchOpen ? tr('收起搜索') : tr('搜索'),
                  selected: searchOpen,
                  onPressed: _search,
                ),
              if (inlineSearch)
                SizedBox(
                  width: (available - toolWidth - 112).clamp(128.0, 240.0),
                  child: CineSearchInput(
                    controller: search,
                    borderRadius: cinePillRadius,
                    hint: widget.searchHint ?? tr('搜索'),
                    onChanged: (_) {},
                  ),
                ),
              ...widget.actions,
            ],
            bottom: PreferredSize(
              preferredSize: Size.fromHeight(bottomHeight),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (ribbon != null)
                    SizedBox(
                      height: ribbonHeight,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: contentInset),
                        child: Align(
                          alignment: compact
                              ? Alignment.topCenter
                              : AlignmentDirectional.centerStart,
                          child: !compact
                              ? ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 460,
                                  ),
                                  child: ribbon,
                                )
                              : ribbon,
                        ),
                      ),
                    ),
                  if (searchHeight > 0)
                    SizedBox(
                      height: searchHeight,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          contentInset,
                          2,
                          contentInset,
                          4,
                        ),
                        child: CineSearchInput(
                          controller: search!,
                          hint: widget.searchHint ?? tr('搜索'),
                          autofocus: true,
                          onChanged: (_) {},
                        ),
                      ),
                    ),
                  if (widget.busy)
                    LinearProgressIndicator(
                      minHeight: 3,
                      semanticsLabel: tr('正在处理'),
                      stopIndicatorColor: Colors.transparent,
                    ),
                ],
              ),
            ),
            toolbarHeight: toolbar,
            horizontalPadding: contentInset,
            scrollOffsetListenable: _offset,
            tierOverride: cinePageGlassTier(context),
          ),
        ),
        PositionedDirectional(
          start: contentInset,
          end: contentInset,
          bottom: batchBottom,
          child: AnimatedSwitcher(
            duration: Motion.of(context, Motion.medium),
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.bottomCenter,
              children: [
                for (final child in previous)
                  IgnorePointer(
                    child: ExcludeSemantics(child: ExcludeFocus(child: child)),
                  ),
                ?current,
              ],
            ),
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: animation.drive(
                  Tween(begin: const Offset(0, .22), end: Offset.zero),
                ),
                child: child,
              ),
            ),
            child: batch == null
                ? const SizedBox.shrink()
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: AppLayoutWidth.readable,
                      ),
                      child: batch,
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class CineBackAction extends StatelessWidget {
  const CineBackAction({super.key, this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => CineRoundAction(
    icon: Icons.arrow_back_rounded,
    label: MaterialLocalizations.of(context).backButtonTooltip,
    onPressed: onPressed ?? () => Navigator.maybePop(context),
  );
}

class CineCollectionScroll extends StatelessWidget {
  const CineCollectionScroll({
    super.key,
    required this.top,
    required this.bottom,
    required this.slivers,
    this.primary,
  });
  final double top;
  final double bottom;
  final List<Widget> slivers;
  final bool? primary;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    primary: primary,
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    slivers: [
      SliverToBoxAdapter(child: SizedBox(height: top + 8)),
      ...slivers,
      SliverToBoxAdapter(child: SizedBox(height: bottom)),
    ],
  );
}

class CineTabViewport extends StatelessWidget {
  const CineTabViewport({
    super.key,
    required this.controller,
    required this.active,
    required this.page,
    this.swipe = true,
  });
  final TabController controller;
  final int active;
  final Widget Function(int index) page;
  final bool swipe;

  @override
  Widget build(BuildContext context) => TabBarView(
    controller: controller,
    physics: swipe ? null : const NeverScrollableScrollPhysics(),
    children: [
      for (var index = 0; index < controller.length; index++)
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (event) =>
              index != active && event.metrics.axis == Axis.vertical,
          child: NotificationListener<ScrollNotification>(
            onNotification: (event) =>
                index != active && event.metrics.axis == Axis.vertical,
            child: page(index),
          ),
        ),
    ],
  );
}

class CinePillRibbon extends StatelessWidget {
  const CinePillRibbon({super.key, required this.children, this.label});
  final List<Widget> children;
  final String? label;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: label,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: CineSpace.spaceXS,
        children: children,
      ),
    ),
  );
}

class CineSourcePills extends StatelessWidget {
  const CineSourcePills({
    super.key,
    required this.sources,
    required this.selected,
    required this.onSelect,
  });
  final List<SourceSite> sources;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => sources.length < 2
      ? const SizedBox.shrink()
      : CinePillRibbon(
          label: tr('站源'),
          children: [
            CineFilterPill(
              label: tr('全部'),
              selected: selected.isEmpty,
              onPressed: () => onSelect(''),
            ),
            for (final site in sources)
              CineFilterPill(
                label: site.name,
                selected: selected == site.id,
                onPressed: () => onSelect(site.id),
              ),
          ],
        );
}

class CineActionPill extends StatelessWidget {
  const CineActionPill({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.danger = false,
    this.autofocus = false,
    this.focusNode,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool danger;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final ink = !enabled
        ? colors.onSurfaceVariant
        : danger
        ? colors.onErrorContainer
        : colors.onPrimary;
    return CinePressable(
      onTap: onPressed,
      autofocus: autofocus,
      focusNode: focusNode,
      focusColor: ink,
      semanticLabel: label,
      borderRadius: cinePillRadius,
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: cinePillRadius,
          color: !enabled
              ? colors.surfaceContainerHigh
              : danger
              ? colors.errorContainer
              : colors.primary,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            if (icon case final icon?) Icon(icon, size: 14.5, color: ink),
            Flexible(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppDesign.of(
                  context,
                ).cardTitle.copyWith(fontSize: 13, color: ink),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CineBatchBar extends StatelessWidget {
  const CineBatchBar({super.key, required this.label, required this.actions});
  final String label;
  final List<Widget> actions;

  static double heightOf(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return (scale.scale(12) * 1.35 +
            math.max(kMinInteractiveDimension, scale.scale(13) * 1.35 + 14) +
            20)
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: heightOf(context),
    child: CineGroupedCard(
      borderRadius: const BorderRadius.all(
        Radius.circular(CineRadius.radiusPanel),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppDesign.of(context).meta,
            ),
          ),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: CinePillRibbon(children: actions),
            ),
          ),
        ],
      ),
    ),
  );
}

class CineDialogPanel extends StatelessWidget {
  const CineDialogPanel({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.playerStyle = false,
    this.scrollable = true,
    this.scrollActions = false,
  });
  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool playerStyle;
  final bool scrollable;
  final bool scrollActions;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        CineSectionHeader(title: title),
        if (scrollActions)
          body
        else
          Flexible(
            child: scrollable ? SingleChildScrollView(child: body) : body,
          ),
        if (actions.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: actions,
          ),
      ],
    );
    return GlassDialog(
      semanticLabel: title,
      playerStyle: playerStyle,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: scrollActions ? SingleChildScrollView(child: content) : content,
    );
  }
}

InputDecoration cineFieldDecoration(
  BuildContext context, {
  String? label,
  String? hint,
  IconData? icon,
}) {
  final design = AppDesign.of(context);
  final colors = Theme.of(context).colorScheme;
  final radius = BorderRadius.circular(CineRadius.radiusControl);
  OutlineInputBorder outline(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: color, width: width),
      );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    prefixIcon: icon == null ? null : Icon(icon, size: CineIconSize.regular),
    labelStyle: design.meta,
    filled: true,
    fillColor: design.surfaceElevated,
    hoverColor: design.surfaceHover,
    constraints: const BoxConstraints(minHeight: 48),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: outline(design.hairline),
    enabledBorder: outline(design.hairline),
    disabledBorder: outline(design.hairline),
    focusedBorder: outline(colors.primary, 1.5),
    errorBorder: outline(colors.error),
    focusedErrorBorder: outline(colors.error, 1.5),
  );
}

AnimationStyle? cineDialogAnimation(BuildContext context) =>
    Motion.reduced(context) ? AnimationStyle.noAnimation : null;

Future<bool> showCineConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool danger = false,
  String? cancelLabel,
}) async {
  final cine = useCineUi(context);
  final cancel = cancelLabel ?? tr('取消');
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (context) {
      void dismiss() => Navigator.pop(context, false);
      void confirm() => Navigator.pop(context, true);
      if (cine) {
        return CineDialogPanel(
          title: title,
          body: Text(message, style: AppDesign.of(context).body),
          actions: [
            CineFilterPill(autofocus: true, label: cancel, onPressed: dismiss),
            CineActionPill(label: action, danger: danger, onPressed: confirm),
          ],
        );
      }
      final colors = Theme.of(context).colorScheme;
      return AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          FocusRing(
            radius: CineRadius.radiusPanel,
            child: TextButton(
              autofocus: true,
              onPressed: dismiss,
              child: Text(cancel),
            ),
          ),
          FocusRing(
            radius: CineRadius.radiusPanel,
            child: FilledButton(
              style: danger
                  ? FilledButton.styleFrom(
                      backgroundColor: colors.error,
                      foregroundColor: colors.onError,
                    )
                  : null,
              onPressed: confirm,
              child: Text(action),
            ),
          ),
        ],
      );
    },
  );
  return accepted == true;
}
