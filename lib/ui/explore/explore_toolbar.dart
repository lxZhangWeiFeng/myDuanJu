import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/source_bar.dart';
import '../widgets/translated_text.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_pressable.dart';
import '../shell/shell_metrics.dart';

class ExploreBrowser extends StatelessWidget {
  const ExploreBrowser({
    super.key,
    required this.store,
    required this.source,
    required this.categories,
    required this.selected,
    required this.scrollOffset,
    required this.onPickSource,
    required this.onSourceActions,
    required this.onOpenSearch,
    required this.searchController,
    required this.onSearchSubmitted,
    required this.onRefresh,
    required this.onLayoutChanged,
    required this.onSelect,
    required this.onManage,
    required this.content,
    this.groups = const [],
    this.selectedGroup = '',
    this.onSelectGroup,
    this.subcategories = const [],
    this.selectedSubcategory = '',
    this.subcategoryTitle = '',
    this.onSelectSubcategory,
  });

  final LocalStore store;
  final SourceSite? source;
  final List<CineChoice<String>> categories;
  final String selected;
  final ValueNotifier<double> scrollOffset;
  final VoidCallback onPickSource;
  final VoidCallback? onSourceActions;
  final VoidCallback? onOpenSearch;
  final TextEditingController searchController;
  final ValueChanged<String>? onSearchSubmitted;
  final VoidCallback onRefresh;
  final ValueChanged<PhoneListLayout> onLayoutChanged;
  final ValueChanged<String> onSelect;
  final VoidCallback? onManage;
  final Widget Function(double) content;
  final List<CineChoice<String>> groups;
  final String selectedGroup;
  final ValueChanged<String>? onSelectGroup;
  final List<CineChoice<String>> subcategories;
  final String selectedSubcategory;
  final String subcategoryTitle;
  final ValueChanged<String>? onSelectSubcategory;
  static const _toolbarHeight = 48.0;
  static const _ribbonHeight = 48.0;
  static const _subRibbonHeight = 44.0;
  static const _subRibbonDividerHeight = 0.5;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(context, constraints.maxWidth),
  );

  Widget _build(BuildContext context, double width) {
    final design = AppDesign.of(context);
    final source = this.source;
    final inset =
        cinePageInset(context) +
        math.max(0, (width - AppLayoutWidth.wideGrid) / 2);
    final compact = isCompactUi(context) || AppBreakpoints.isCompact(width);
    final tier = cinePageGlassTier(context);
    final scaler = MediaQuery.textScalerOf(context);
    final toolbar = math.max(
      !compact && source != null
          ? CineSearchInput.heightOf(context)
          : _toolbarHeight,
      (scaler.scale(16) * 1.25).ceilToDouble() + 16,
    );
    final ribbonHeight = math.max(
      _ribbonHeight,
      (scaler.scale(12.5) * 1.35).ceilToDouble() + 18,
    );
    final hasSub = source != null && subcategories.isNotEmpty;
    final groupsInTitle = groups.isNotEmpty && !compact && width >= 900;
    final groupsInNavigation = groups.isNotEmpty && !groupsInTitle;
    final showPrimary = groups.isEmpty || categories.length > 1 || hasSub;
    final subRibbonHeight = hasSub
        ? math.max(
            _subRibbonHeight,
            (scaler.scale(12) * 1.35).ceilToDouble() + 16,
          )
        : 0.0;
    final totalRibbonHeight =
        (showPrimary ? ribbonHeight : 0) +
        (groupsInNavigation && !hasSub ? ribbonHeight : 0) +
        subRibbonHeight +
        (hasSub ? _subRibbonDividerHeight : 0);
    final top =
        MediaQuery.paddingOf(context).top +
        toolbar +
        (source == null ? 0 : totalRibbonHeight);
    final sourceCapsule = _SourceCapsule(
      name: source?.name ?? tr('发现'),
      onTap: source == null ? null : onPickSource,
      onLongPress: onSourceActions,
    );
    final capsule = !groupsInTitle
        ? sourceCapsule
        : Row(
            spacing: CineSpace.spaceXS,
            children: [
              Flexible(child: sourceCapsule),
              Flexible(child: _groupSwitch()),
            ],
          );
    final header = compact || source == null
        ? capsule
        : Row(
            spacing: CineSpace.spaceSM,
            children: [
              Flexible(child: capsule),
              Expanded(
                flex: 2,
                child: LayoutBuilder(
                  builder: (context, constraints) => Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: ListenableBuilder(
                      listenable: store.searchListenable,
                      builder: (context, _) => RecentSearchField(
                        key: ValueKey(source.id),
                        width: math.min(520, constraints.maxWidth),
                        hint: tr('搜索剧名'),
                        controller: searchController,
                        recent: store.recentSearches,
                        onSubmitted: onSearchSubmitted!,
                        onForget: (query) =>
                            store.forgetSearch(query).catchError((Object _) {}),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
    final primaryRibbon = source == null
        ? null
        : SizedBox(
            height: ribbonHeight,
            child: _CategoryRibbon(
              key: ValueKey(source.id),
              choices: categories,
              selected: selected,
              onSelect: onSelect,
              horizontalInset: groupsInNavigation && hasSub ? 0 : inset,
            ),
          );
    final ribbon = source == null || totalRibbonHeight == 0
        ? null
        : PreferredSize(
            preferredSize: Size.fromHeight(totalRibbonHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (groupsInNavigation && !hasSub)
                  SizedBox(
                    height: ribbonHeight,
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: inset),
                      child: _groupSwitch(),
                    ),
                  ),
                if (showPrimary)
                  if (groupsInNavigation && hasSub)
                    Row(
                      spacing: CineSpace.spaceXS,
                      children: [
                        Padding(
                          padding: EdgeInsetsDirectional.only(start: inset),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: math.min(140, width * .35),
                            ),
                            child: CineFilterPill(
                              label:
                                  groups
                                      .where(
                                        (group) => group.value == selectedGroup,
                                      )
                                      .firstOrNull
                                      ?.label ??
                                  groups.first.label,
                              maxLines: 1,
                              icon: Icons.expand_more_rounded,
                              onPressed: () => _pickGroup(context),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: EdgeInsetsDirectional.only(end: inset),
                            child: primaryRibbon!,
                          ),
                        ),
                      ],
                    )
                  else
                    primaryRibbon!,
                if (hasSub)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: inset),
                    child: Divider(
                      height: _subRibbonDividerHeight,
                      thickness: 0.5,
                      color: design.hairline.withValues(alpha: 0.55),
                    ),
                  ),
                if (hasSub)
                  SizedBox(
                    height: subRibbonHeight,
                    child: _SubCategoryRibbon(
                      key: ValueKey((source.id, selected)),
                      choices: subcategories,
                      selected: selectedSubcategory,
                      title: subcategoryTitle,
                      horizontalInset: inset,
                      onSelect: onSelectSubcategory,
                    ),
                  ),
              ],
            ),
          );
    return Scaffold(
      backgroundColor: design.canvas,
      body: Stack(
        fit: StackFit.expand,
        children: [
          SafeArea(
            top: false,
            bottom: false,
            child: source == null ? _noSource(context, top) : content(top),
          ),
          PositionedDirectional(
            top: 0,
            start: 0,
            end: 0,
            child: Builder(
              builder: (context) {
                final blur = CoverBlurScope.of(context);
                final actions = [
                  if (source != null && blur != null && blur.enabled)
                    CineRoundAction(
                      icon: blur.mode == CoverBlur.off
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                      label: blur.mode == CoverBlur.off
                          ? tr('模糊封面')
                          : tr('显示封面'),
                      selected: blur.mode != CoverBlur.off,
                      glow: blur.mode != CoverBlur.off,
                      haptic: CineHaptic.selection,
                      onPressed: blur.onToggle,
                    ),
                  if (source != null &&
                      AppScope.formFactorOf(context) == FormFactor.phone)
                    _layoutButton(source.id),
                  if (onOpenSearch != null)
                    CineRoundAction(
                      icon: Icons.search_rounded,
                      label: tr('搜索'),
                      onPressed: onOpenSearch,
                    ),
                  if (source != null && isDesktopUi(context))
                    CineRoundAction(
                      icon: Icons.refresh_rounded,
                      label: tr('刷新'),
                      onPressed: onRefresh,
                    ),
                ];

                return CineGlassAppBar(
                  title: header,
                  actions: actions,
                  bottom: ribbon,
                  horizontalPadding: inset,
                  toolbarHeight: toolbar,
                  scrollOffsetListenable: source == null ? null : scrollOffset,
                  tierOverride: tier,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupSwitch() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: CineSpace.spaceXXS,
      children: [
        for (final group in groups)
          CineFilterPill(
            label: group.label,
            maxLines: 1,
            selected: group.value == selectedGroup,
            onPressed: () => onSelectGroup?.call(group.value),
          ),
      ],
    ),
  );

  Future<void> _pickGroup(BuildContext context) async {
    final value = await showCineChoices(
      context,
      title: tr('切换分组'),
      choices: groups,
      selected: selectedGroup,
    );
    if (context.mounted &&
        value != null &&
        groups.any((group) => group.value == value)) {
      onSelectGroup?.call(value);
    }
  }

  Widget _layoutButton(String sourceId) => ListenableBuilder(
    listenable: Listenable.merge([
      CoverAspectCache.instance.sourceChanges,
      store.layoutListenable,
    ]),
    builder: (context, _) {
      final layout = phoneLayoutForAspect(
        store.phoneListLayout,
        CoverAspectCache.instance.aspectForSource(sourceId),
      );
      final (icon, label) = switch (layout) {
        PhoneListLayout.threeColumns => (Icons.grid_on_rounded, tr('三列海报')),
        PhoneListLayout.twoColumns => (Icons.grid_view_rounded, tr('两列海报')),
        PhoneListLayout.cards => (Icons.view_agenda_outlined, tr('单列大图')),
      };
      return CineRoundAction(
        icon: icon,
        label: '${tr('手机列表布局')} · $label',
        haptic: CineHaptic.none,
        onPressed: () => onLayoutChanged(layout),
      );
    },
  );

  Widget _noSource(BuildContext context, double top) {
    final installed = SourceSite.allValues.isNotEmpty;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(
            top: top,
            bottom: ShellMetrics.bottomClearanceOf(context),
          ),
          sliver: SliverFillRemaining(
            hasScrollBody: false,
            child: CineEmptyState(
              icon: installed
                  ? Icons.public_off_rounded
                  : Icons.extension_off_rounded,
              title: installed ? tr('暂无可用站源') : tr('还没有安装站源'),
              description: installed
                  ? tr('请在 我的 › 模块 中开启站源，或联系管理员开放权限。')
                  : onManage != null
                  ? tr('站源以模块的形式提供，请在 我的 › 模块 安装。')
                  : tr('请联系管理员安装站源模块。'),
              primaryAction: onManage == null
                  ? null
                  : CineEmptyAction(
                      label: tr('管理站源'),
                      icon: Icons.extension_rounded,
                      onPressed: onManage!,
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SourceCapsule extends StatelessWidget {
  const _SourceCapsule({required this.name, this.onTap, this.onLongPress});

  final String name;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final title = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: design.pageTitle.copyWith(fontSize: 16),
    );
    if (onTap == null) return Semantics(header: true, child: title);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: CinePressable(
        minHeight: 40,
        borderRadius: cinePillRadius,
        onTap: onTap,
        onLongPress: onLongPress,
        semanticLabel: '${tr('切换站源')} · $name',
        semanticHint: onLongPress == null ? null : tr('长按或右键查看更多操作'),
        child: Container(
          constraints: const BoxConstraints(minHeight: 34),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: design.surfaceElevated,
            border: Border.all(color: design.hairline),
            borderRadius: cinePillRadius,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Flexible(child: title),
              Icon(
                Icons.expand_more_rounded,
                size: CineIconSize.sm,
                color: design.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryRibbon extends StatefulWidget {
  const _CategoryRibbon({
    super.key,
    required this.choices,
    required this.selected,
    required this.onSelect,
    required this.horizontalInset,
  });

  final List<CineChoice<String>> choices;
  final String selected;
  final ValueChanged<String> onSelect;
  final double horizontalInset;

  @override
  State<_CategoryRibbon> createState() => _CategoryRibbonState();
}

class _CategoryRibbonState extends State<_CategoryRibbon> {
  final _selected = GlobalKey();

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(covariant _CategoryRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) _reveal(animate: true);
  }

  void _reveal({required bool animate}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _selected.currentContext;
        if (!mounted || target == null) return;
        Scrollable.ensureVisible(
          target,
          alignment: .4,
          duration: animate ? Motion.of(target, Motion.short) : Duration.zero,
          curve: Motion.standard,
        );
      });

  Future<void> _pick() async {
    final before = widget.choices;
    final value = await showCineChoices(
      context,
      title: tr('全部分类'),
      choices: before,
      selected: widget.selected,
    );
    if (mounted &&
        value != null &&
        widget.choices.any((choice) => choice.value == value)) {
      widget.onSelect(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final label = tr('全部分类');
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          Expanded(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => LinearGradient(
                begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
                end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                colors: const [Colors.white, Colors.white, Colors.transparent],
                stops: [0, (1 - 20 / bounds.width).clamp(0, 1).toDouble(), 1],
              ).createShader(bounds),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsetsDirectional.only(
                  start: widget.horizontalInset,
                  end: 22,
                ),
                child: Row(
                  spacing: 6,
                  children: [
                    for (final choice in widget.choices)
                      KeyedSubtree(
                        key: choice.value == widget.selected
                            ? _selected
                            : ValueKey(choice.value),
                        child: _pill(choice),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsetsDirectional.only(end: widget.horizontalInset),
            child:
                constraints.maxWidth >= 356 &&
                    MediaQuery.textScalerOf(context).scale(12.5) < 22
                ? CineFilterPill(
                    label: label,
                    maxLines: 1,
                    icon: Icons.apps_rounded,
                    onPressed: _pick,
                  )
                : CineRoundAction(
                    compact: true,
                    icon: Icons.apps_rounded,
                    label: label,
                    onPressed: _pick,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pill(CineChoice<String> choice) {
    Widget button(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: CineFilterPill(
        label: text,
        maxLines: 1,
        selected: choice.value == widget.selected,
        onPressed: () => widget.onSelect(choice.value),
      ),
    );
    return choice.translate
        ? TranslatedText(
            choice.label,
            placeholder: button(choice.label),
            builder: (text) => button('${choice.label} · $text'),
          )
        : button(choice.label);
  }
}

class _SubCategoryRibbon extends StatefulWidget {
  const _SubCategoryRibbon({
    super.key,
    required this.choices,
    required this.selected,
    required this.title,
    required this.horizontalInset,
    this.onSelect,
  });

  final List<CineChoice<String>> choices;
  final String selected;
  final String title;
  final double horizontalInset;
  final ValueChanged<String>? onSelect;

  @override
  State<_SubCategoryRibbon> createState() => _SubCategoryRibbonState();
}

class _SubCategoryRibbonState extends State<_SubCategoryRibbon> {
  final _keys = <String, GlobalKey>{};
  bool _overflows = false;
  bool _fadeEnd = false;
  double? _viewportWidth;

  @override
  void initState() {
    super.initState();
    if (widget.choices.firstOrNull?.value != widget.selected) {
      _reveal(animate: false);
    }
  }

  @override
  void didUpdateWidget(covariant _SubCategoryRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _keys.removeWhere(
      (id, _) => !widget.choices.any((choice) => choice.value == id),
    );
    if (widget.selected != oldWidget.selected) _reveal(animate: true);
  }

  void _reveal({required bool animate, bool onlyIfNeeded = false}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _keys[widget.selected]?.currentContext;
        if (!mounted || target == null) return;
        if (onlyIfNeeded) {
          final tab = target.findRenderObject();
          final viewport = Scrollable.of(target).context.findRenderObject();
          if (tab is RenderBox && viewport is RenderBox) {
            final offset = tab.localToGlobal(Offset.zero, ancestor: viewport);
            if (offset.dx >= 0 &&
                offset.dx + tab.size.width <= viewport.size.width) {
              return;
            }
          }
        }
        Scrollable.ensureVisible(
          target,
          alignment: 0.4,
          duration: animate ? Motion.of(target, Motion.short) : Duration.zero,
          curve: Motion.standard,
        );
      });

  bool _metricsChanged(
    ScrollMetrics metrics,
    double availableWidth,
    double endPadding,
  ) {
    if (metrics.axis != Axis.horizontal) return false;
    final contentWidth =
        metrics.viewportDimension +
        metrics.maxScrollExtent +
        widget.horizontalInset -
        endPadding;
    final overflows = contentWidth > availableWidth + 2;
    final resized =
        _viewportWidth != null && _viewportWidth != metrics.viewportDimension;
    _viewportWidth = metrics.viewportDimension;
    if (resized) _reveal(animate: false, onlyIfNeeded: true);
    final fadeEnd = overflows && metrics.extentAfter > 2;
    if (_overflows != overflows || _fadeEnd != fadeEnd) {
      setState(() {
        _overflows = overflows;
        _fadeEnd = fadeEnd;
      });
    }
    return false;
  }

  Future<void> _pick() async {
    final value = await showCineChoices(
      context,
      title: widget.title,
      choices: widget.choices,
      selected: widget.selected,
    );
    if (mounted &&
        value != null &&
        widget.choices.any((choice) => choice.value == value)) {
      widget.onSelect?.call(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, constraints) {
        final endPadding = _overflows
            ? CineSpace.spaceSM
            : widget.horizontalInset;
        return Row(
          children: [
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) => _metricsChanged(
                  notification.metrics,
                  constraints.maxWidth,
                  endPadding,
                ),
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) => _metricsChanged(
                    notification.metrics,
                    constraints.maxWidth,
                    endPadding,
                  ),
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => LinearGradient(
                      begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
                      end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                      colors: [
                        Colors.white,
                        Colors.white,
                        _overflows && _fadeEnd
                            ? Colors.transparent
                            : Colors.white,
                      ],
                      stops: [
                        0,
                        (1 - 16 / math.max(bounds.width, 1))
                            .clamp(0, 1)
                            .toDouble(),
                        1,
                      ],
                    ).createShader(bounds),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsetsDirectional.only(
                        start: widget.horizontalInset,
                        end: endPadding,
                      ),
                      child: Row(
                        spacing: CineSpace.spaceXXS,
                        children: [
                          for (final choice in widget.choices)
                            _SubCategoryChip(
                              key: _keys.putIfAbsent(
                                choice.value,
                                GlobalKey.new,
                              ),
                              choice: choice,
                              height: constraints.maxHeight,
                              active: choice.value == widget.selected,
                              onPressed: widget.onSelect == null
                                  ? null
                                  : () => widget.onSelect!(choice.value),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_overflows)
              Padding(
                padding: EdgeInsetsDirectional.only(
                  end: widget.horizontalInset,
                ),
                child: SizedBox(
                  height: constraints.maxHeight,
                  child: CineRoundAction(
                    compact: true,
                    icon: Icons.tune_rounded,
                    label: '${widget.title} · ${tr('全部分类')}',
                    onPressed: widget.onSelect == null ? null : _pick,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SubCategoryChip extends StatelessWidget {
  const _SubCategoryChip({
    super.key,
    required this.choice,
    required this.height,
    required this.active,
    this.onPressed,
  });

  final CineChoice<String> choice;
  final double height;
  final bool active;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final solid = design.glassTier == GlassTier.accessibleSolid;
    final ink = active
        ? solid
              ? colors.onSecondaryContainer
              : colors.primary
        : design.textSecondary;
    Widget button(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: CinePressable(
        minWidth: 40,
        minHeight: height,
        selected: active,
        mutuallyExclusive: true,
        haptic: CineHaptic.selection,
        borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
        onTap: onPressed,
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                alignment: Alignment.center,
                constraints: const BoxConstraints(minHeight: 26),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3.5,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
                  color: active
                      ? solid
                            ? colors.secondaryContainer
                            : colors.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  border: !active
                      ? Border.all(
                          width: solid ? 1.0 : 0.75,
                          color: Colors.transparent,
                        )
                      : solid
                      ? Border.all(color: colors.primary)
                      : Border.all(
                          width: 0.75,
                          color: colors.primary.withValues(alpha: 0.34),
                        ),
                ),
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: design.meta.copyWith(
                    color: ink,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return choice.translate
        ? TranslatedText(
            choice.label,
            placeholder: button(choice.label),
            builder: (text) => button('${choice.label} · $text'),
          )
        : button(choice.label);
  }
}
