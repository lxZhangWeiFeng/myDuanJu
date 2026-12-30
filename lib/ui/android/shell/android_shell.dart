import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../background_playback.dart';
import '../../../cast_session.dart';
import '../../../download_overview.dart';
import '../../../local_store.dart';
import '../../app_scope.dart';
import '../../player/docked_playback_bar.dart';
import '../../shell/app_tab.dart';
import '../../theme/app_design.dart';
import '../../theme/motion.dart';
import '../../widgets/motion/motion_widgets.dart';
import '../../components/cine_pressable.dart';
import '../../components/glass_surface.dart';
import '../../shell/shell_metrics.dart';

export '../../shell/shell_metrics.dart';

const _navDockRadius = BorderRadius.all(Radius.circular(CineRadius.radiusLG));
const _selectionRadius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));

class AndroidShell extends StatefulWidget {
  const AndroidShell({
    super.key,
    required this.store,
    required this.phone,
    required this.foreground,
    required this.hasNavDock,
    required this.barsShown,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    required this.child,
  });

  final LocalStore store;
  final bool phone;
  final bool foreground;
  final bool hasNavDock;
  final ValueListenable<bool> barsShown;
  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final Widget child;

  @override
  State<AndroidShell> createState() => _AndroidShellState();
}

class _AndroidShellState extends State<AndroidShell> {
  BackgroundPlaybackController? _background;
  CastSessionController? _cast;
  bool _hasDockedBar = false;

  bool get _hasUsableSession =>
      (_background?.session?.usable ?? false) || (_cast?.showMiniBar ?? false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    final background = scope.backgroundPlayback;
    final cast = scope.castSession;
    if (identical(_background, background) && identical(_cast, cast)) return;
    _background?.removeListener(_dockChanged);
    _cast?.removeListener(_dockChanged);
    _background = background;
    _cast = cast;
    _hasDockedBar = _hasUsableSession;
    _background?.addListener(_dockChanged);
    _cast?.addListener(_dockChanged);
  }

  void _dockChanged() {
    final usable = _hasUsableSession;
    if (usable != _hasDockedBar) setState(() => _hasDockedBar = usable);
  }

  @override
  void dispose() {
    _background?.removeListener(_dockChanged);
    _cast?.removeListener(_dockChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasNavDock = widget.phone && widget.hasNavDock;
    final occupiedHeight = CineDockSizes.occupiedHeight(
      context,
      hasNavDock: hasNavDock,
      hasDockedBar: _hasDockedBar,
    );
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final tier = widget.foreground ? null : GlassTier.tintedGlass;
    final pane = Scaffold(
      extendBody: true,
      body: ShellMetrics(
        bottomClearance: bottomDockClearance(
          context,
          hasNavDock: hasNavDock,
          hasDockedBar: _hasDockedBar,
        ),
        hasNavDock: hasNavDock,
        hasDockedBar: _hasDockedBar,
        hasRail: !widget.phone,
        child: widget.child,
      ),
      bottomNavigationBar: occupiedHeight == 0
          ? null
          : SizedBox(
              height: safeBottom + occupiedHeight,
              child: ValueListenableBuilder<bool>(
                valueListenable: widget.barsShown,
                builder: (context, shown, child) {
                  final navShown = hasNavDock && shown;
                  final bottom = safeBottom + CineDockSizes.bottomGap;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      if (hasNavDock)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: bottom,
                          child: _HidingNavDock(
                            shown: navShown,
                            foreground: widget.foreground && !_hasDockedBar,
                            bottom: bottom,
                            builder: (tier) => GlassNavDock(
                              tabs: widget.tabs,
                              selected: widget.selected,
                              onSelect: widget.onSelect,
                              downloads: widget.downloads,
                              tierOverride: tier,
                            ),
                          ),
                        ),
                      if (_hasDockedBar)
                        _MovingPlaybackBar(
                          store: widget.store,
                          bottom:
                              bottom +
                              (navShown
                                  ? CineDockSizes.navHeight +
                                        CineDockSizes.betweenGap
                                  : 0),
                          foreground: widget.foreground,
                        ),
                    ],
                  );
                },
              ),
            ),
    );
    final canExpand = AppBreakpoints.isWide(AppBreakpoints.of(context));
    final expanded = canExpand && widget.store.sideBarExpanded;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return BackdropGroup(
      child: widget.phone
          ? pane
          : ColoredBox(
              color: AppDesign.of(context).canvas,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GlassNavRail(
                    tabs: widget.tabs,
                    selected: widget.selected,
                    onSelect: widget.onSelect,
                    downloads: widget.downloads,
                    expanded: expanded,
                    onToggle: canExpand
                        ? () => widget.store.setSideBarExpanded(!expanded)
                        : null,
                    tierOverride: _hasDockedBar ? GlassTier.tintedGlass : tier,
                  ),
                  Expanded(
                    child: RepaintBoundary(
                      child: MediaQuery.removePadding(
                        context: context,
                        removeLeft: !rtl,
                        removeRight: rtl,
                        child: pane,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _MovingPlaybackBar extends StatefulWidget {
  const _MovingPlaybackBar({
    required this.store,
    required this.bottom,
    required this.foreground,
  });

  final LocalStore store;
  final double bottom;
  final bool foreground;

  @override
  State<_MovingPlaybackBar> createState() => _MovingPlaybackBarState();
}

class _MovingPlaybackBarState extends State<_MovingPlaybackBar> {
  bool _settled = true;

  @override
  void didUpdateWidget(_MovingPlaybackBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bottom != widget.bottom) _settled = false;
  }

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.medium);
    final frost = widget.foreground && (_settled || duration == Duration.zero);
    return AnimatedPositioned(
      left: 0,
      right: 0,
      bottom: widget.bottom,
      duration: duration,
      curve: Motion.standard,
      onEnd: () {
        if (!_settled) setState(() => _settled = true);
      },
      child: DockedPlaybackBar(
        store: widget.store,
        inAndroidShell: true,
        androidTierOverride: frost ? null : GlassTier.tintedGlass,
      ),
    );
  }
}

class _HidingNavDock extends StatefulWidget {
  const _HidingNavDock({
    required this.shown,
    required this.foreground,
    required this.bottom,
    required this.builder,
  });

  final bool shown;
  final bool foreground;
  final double bottom;
  final Widget Function(GlassTier?) builder;

  @override
  State<_HidingNavDock> createState() => _HidingNavDockState();
}

class _HidingNavDockState extends State<_HidingNavDock> {
  late bool _settled = widget.shown;

  @override
  void didUpdateWidget(covariant _HidingNavDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) _settled = false;
  }

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.medium);
    final shown = widget.shown;
    final useFrost =
        widget.foreground && shown && (_settled || duration == Duration.zero);
    final slide =
        (CineDockSizes.navHeight + widget.bottom + CineSpace.spaceXS) /
        CineDockSizes.navHeight;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: ExcludeSemantics(
          excluding: !shown,
          child: AnimatedSlide(
            offset: shown ? Offset.zero : Offset(0, slide),
            duration: duration,
            curve: Motion.standard,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: duration,
              curve: Motion.standard,
              onEnd: () {
                if (widget.shown && !_settled) setState(() => _settled = true);
              },
              child: widget.builder(useFrost ? null : GlassTier.tintedGlass),
            ),
          ),
        ),
      ),
    );
  }
}

class GlassNavDock extends StatelessWidget {
  const GlassNavDock({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    this.tierOverride,
  });

  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final GlassTier? tierOverride;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    bottom: false,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: cinePageInset(context)),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppLayoutWidth.compactDialog,
          ),
          child: SizedBox(
            height: CineDockSizes.navHeight,
            width: double.infinity,
            child: GlassSurface(
              borderRadius: _navDockRadius,
              tierOverride: tierOverride,
              padding: const EdgeInsets.all(CineSpace.spaceXXS),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final minimum = tabs.length * kMinInteractiveDimension;
                  final track = _track(context);
                  return constraints.maxWidth >= minimum
                      ? track
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(width: minimum, child: track),
                        );
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _track(BuildContext context) {
    final index = tabs.indexOf(selected);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (index >= 0)
          IgnorePointer(
            child: AnimatedAlign(
              alignment: AlignmentDirectional(
                tabs.length == 1 ? 0 : 2 * index / (tabs.length - 1) - 1,
                0,
              ),
              duration: Motion.of(context, Motion.medium),
              curve: Motion.standard,
              child: FractionallySizedBox(
                widthFactor: 1 / tabs.length,
                heightFactor: 1,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 2),
                  child: _NavHighlight(),
                ),
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final tab in tabs)
              Expanded(
                child: _NavItem(
                  tab: tab,
                  selected: tab == selected,
                  downloads: downloads,
                  onTap: () => onSelect(tab),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class GlassNavRail extends StatelessWidget {
  const GlassNavRail({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    required this.expanded,
    this.onToggle,
    this.tierOverride,
  });

  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final bool expanded;
  final VoidCallback? onToggle;
  final GlassTier? tierOverride;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final toggle = expanded ? tr('收起侧栏') : tr('展开侧栏');
    return SafeArea(
      left: !rtl,
      right: rtl,
      child: Padding(
        padding: const EdgeInsets.all(CineSpace.spaceSM),
        child: AnimatedContainer(
          key: const ValueKey('side-bar'),
          width: expanded ? 208 : 68,
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          child: GlassSurface(
            borderRadius: _navDockRadius,
            tierOverride: tierOverride,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(CineSpace.spaceXS),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CineSpace.spaceXXS,
                children: [
                  if (onToggle != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Tooltip(
                        message: toggle,
                        excludeFromSemantics: true,
                        child: CinePressable(
                          borderRadius: _selectionRadius,
                          semanticLabel: toggle,
                          onTap: onToggle,
                          child: ToggleIconSwitcher(
                            child: Icon(
                              expanded
                                  ? Icons.menu_open_rounded
                                  : Icons.menu_rounded,
                              key: ValueKey(expanded),
                            ),
                          ),
                        ),
                      ),
                    ),
                  for (final tab in tabs)
                    SizedBox(
                      height: 48,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          IgnorePointer(
                            child: AnimatedOpacity(
                              duration: Motion.of(context, Motion.short),
                              curve: Motion.standard,
                              opacity: selected == tab ? 1 : 0,
                              child: const _NavHighlight(),
                            ),
                          ),
                          _NavItem(
                            tab: tab,
                            selected: selected == tab,
                            downloads: downloads,
                            onTap: () => onSelect(tab),
                            rail: true,
                            expanded: expanded,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavHighlight extends StatelessWidget {
  const _NavHighlight();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: _selectionRadius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              colors.primary.withValues(alpha: 0.13),
              colors.primaryContainer,
            ),
            colors.primaryContainer,
          ],
        ),
        border: Border.all(
          color: design.glassTier == GlassTier.accessibleSolid
              ? colors.onPrimaryContainer
              : colors.primary.withValues(alpha: 0.18),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.tab,
    required this.selected,
    required this.downloads,
    required this.onTap,
    this.rail = false,
    this.expanded = false,
  });

  final AppTab tab;
  final bool selected;
  final DownloadOverview downloads;
  final VoidCallback onTap;
  final bool rail;
  final bool expanded;

  @override
  Widget build(BuildContext context) => tab == AppTab.mine
      ? ListenableBuilder(
          listenable: downloads,
          builder: (context, _) => _item(context, downloads.active),
        )
      : _item(context, 0);

  Widget _item(BuildContext context, int count) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final ink = selected ? colors.onPrimaryContainer : design.textSecondary;
    final icon = selected
        ? tab.selectedIcon
        : tab == AppTab.history
        ? Icons.history_toggle_off_rounded
        : tab.icon;
    final symbol = SizedBox.square(
      dimension: 22,
      child: Badge(
        isLabelVisible: count > 0,
        backgroundColor: colors.primary,
        textColor: colors.onPrimary,
        textStyle: design.micro,
        offset: const Offset(7, -3),
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count.clamp(0, 100)),
          ),
        ),
        child: ToggleIconSwitcher(
          child: Icon(
            icon,
            key: ValueKey(icon),
            size: CineIconSize.regular,
            color: ink,
          ),
        ),
      ),
    );
    final label = Text(
      tab.label,
      style: (rail ? design.cardTitle : design.micro).copyWith(color: ink),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final pressable = CinePressable(
      key: ValueKey('nav-${tab.name}'),
      borderRadius: _selectionRadius,
      expand: true,
      selected: selected,
      mutuallyExclusive: true,
      semanticLabel: count > 0
          ? '${tab.label} · ${tr('下载中 {0}', [count])}'
          : tab.label,
      haptic: selected ? CineHaptic.none : CineHaptic.selection,
      onTap: onTap,
      child: rail
          ? Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                SizedBox(width: 50, child: Center(child: symbol)),
                if (expanded)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        end: CineSpace.spaceSM,
                      ),
                      child: label,
                    ),
                  ),
              ],
            )
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 2,
              children: [
                symbol,
                Flexible(child: label),
              ],
            ),
    );
    return rail && !expanded
        ? Tooltip(
            message: tab.label,
            excludeFromSemantics: true,
            child: pressable,
          )
        : pressable;
  }
}
