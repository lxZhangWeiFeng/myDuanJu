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
  static const _toolbarHeight = 48.0;
  static const _ribbonHeight = 48.0;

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
    final top =
        MediaQuery.paddingOf(context).top +
        toolbar +
        (source == null ? 0 : ribbonHeight);
    final capsule = _SourceCapsule(
      name: source?.name ?? tr('发现'),
      onTap: source == null ? null : onPickSource,
      onLongPress: onSourceActions,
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
    final ribbon = source == null
        ? null
        : PreferredSize(
            preferredSize: Size.fromHeight(ribbonHeight),
            child: SizedBox(
              height: ribbonHeight,
              child: _CategoryRibbon(
                key: ValueKey(source.id),
                choices: categories,
                selected: selected,
                onSelect: onSelect,
                horizontalInset: inset,
              ),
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
