import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../background_playback.dart';
import '../../cast_session.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../components/cine_pressable.dart';
import '../components/glass_surface.dart';
import '../player/docked_playback_bar.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import 'app_tab.dart';
import 'shell_metrics.dart';

const _navDockRadius = BorderRadius.all(Radius.circular(CineRadius.radiusPill));
const _railRadius = BorderRadius.all(Radius.circular(CineRadius.radiusControl));

class CinemaShell extends StatefulWidget {
  const CinemaShell({
    super.key,
    required this.store,
    required this.compact,
    required this.foreground,
    required this.covered,
    required this.barsShown,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    this.channelUnread,
    required this.child,
  });

  final LocalStore store;
  final bool compact;
  final bool foreground;
  final bool covered;
  final ValueListenable<bool> barsShown;
  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final ValueListenable<int>? channelUnread;
  final Widget child;

  @override
  State<CinemaShell> createState() => _CinemaShellState();
}

class _CinemaShellState extends State<CinemaShell> {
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
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final rail = !widget.compact;
    final canExpand = AppBreakpoints.isWide(AppBreakpoints.of(context));
    final expanded = canExpand && widget.store.sideBarExpanded;
    return BackdropGroup(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (rail)
            CinemaSideRail(
              tabs: widget.tabs,
              selected: widget.selected,
              onSelect: widget.onSelect,
              downloads: widget.downloads,
              channelUnread: widget.channelUnread,
              expanded: expanded,
              onToggle: canExpand
                  ? () => widget.store.setSideBarExpanded(!expanded)
                  : null,
            ),
          Expanded(
            child: RepaintBoundary(
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: rail && !rtl,
                removeRight: rail && rtl,
                child: Builder(builder: _pane),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pane(BuildContext context) {
    final hasNavDock = widget.compact && !widget.covered;
    final clearance = bottomDockClearance(
      context,
      hasNavDock: hasNavDock,
      hasDockedBar: _hasDockedBar,
    );
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottom = safeBottom + CineDockSizes.bottomGap;
    return Scaffold(
      extendBody: true,
      body: ShellMetrics(
        bottomClearance: clearance,
        hasNavDock: hasNavDock,
        hasDockedBar: _hasDockedBar,
        hasRail: !widget.compact,
        child: widget.child,
      ),
      bottomNavigationBar: !hasNavDock && !_hasDockedBar
          ? null
          : SizedBox(
              height: clearance - CineSpace.spaceMD,
              child: ValueListenableBuilder<bool>(
                valueListenable: widget.barsShown,
                builder: (context, shown, _) {
                  final navShown = hasNavDock && shown;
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
                            builder: (tier) => CinemaNavDock(
                              tabs: widget.tabs,
                              selected: widget.selected,
                              onSelect: widget.onSelect,
                              downloads: widget.downloads,
                              channelUnread: widget.channelUnread,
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
        inShell: true,
        tierOverride: frost ? null : GlassTier.tintedGlass,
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

class CinemaNavDock extends StatelessWidget {
  const CinemaNavDock({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    this.channelUnread,
    this.tierOverride,
  });

  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final ValueListenable<int>? channelUnread;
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
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: _navDockRadius,
                      border:
                          AppDesign.of(context).glassTier ==
                              GlassTier.accessibleSolid
                          ? Border.all(
                              color: Theme.of(context).colorScheme.primary,
                              width: 2,
                            )
                          : null,
                      color: Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: .15),
                    ),
                  ),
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
                  channelUnread: channelUnread,
                  onTap: () => onSelect(tab),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class CinemaSideRail extends StatelessWidget {
  const CinemaSideRail({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.downloads,
    this.channelUnread,
    required this.expanded,
    required this.onToggle,
  });

  final List<AppTab> tabs;
  final AppTab selected;
  final ValueChanged<AppTab> onSelect;
  final DownloadOverview downloads;
  final ValueListenable<int>? channelUnread;
  final bool expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: design.surfaceCard,
        border: BorderDirectional(end: BorderSide(color: design.hairline)),
      ),
      child: SafeArea(
        left: !rtl,
        right: rtl,
        child: AnimatedContainer(
          key: const ValueKey('side-bar'),
          width: expanded ? 220 : 72,
          duration: Motion.of(context, Motion.medium),
          curve: Motion.standard,
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(
              horizontal: CineSpace.spaceXS,
              vertical: CineSpace.spaceMD,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CineSpace.spaceXXS,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: CineSpace.spaceMD),
                  child: LayoutBuilder(builder: _header),
                ),
                for (final tab in tabs)
                  SizedBox(
                    height: 52,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimatedContainer(
                          duration: Motion.of(context, Motion.short),
                          decoration: BoxDecoration(
                            border:
                                selected == tab &&
                                    design.glassTier ==
                                        GlassTier.accessibleSolid
                                ? Border.all(color: colors.primary, width: 2)
                                : null,
                            color: selected == tab
                                ? colors.primary.withValues(alpha: .12)
                                : Colors.transparent,
                            borderRadius: _railRadius,
                          ),
                          alignment: AlignmentDirectional.centerStart,
                          child: AnimatedContainer(
                            duration: Motion.of(context, Motion.short),
                            width: 3,
                            height: selected == tab ? 22 : 0,
                            decoration: BoxDecoration(
                              color: colors.primary,
                              borderRadius: _navDockRadius,
                            ),
                          ),
                        ),
                        _NavItem(
                          tab: tab,
                          selected: selected == tab,
                          downloads: downloads,
                          channelUnread: channelUnread,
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
    );
  }

  Widget _header(BuildContext context, BoxConstraints box) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final toggle = expanded ? tr('收起侧栏') : tr('展开侧栏');
    final brand = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        borderRadius: _railRadius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(colors.primary, colors.onPrimary, .18)!,
            colors.primary,
          ],
        ),
      ),
      child: Icon(Icons.play_arrow_rounded, size: 26, color: colors.onPrimary),
    );
    final button = Tooltip(
      message: toggle,
      excludeFromSemantics: true,
      child: CinePressable(
        borderRadius: _railRadius,
        semanticLabel: toggle,
        onTap: onToggle,
        child: SizedBox.square(
          dimension: 40,
          child: Center(
            child: ToggleIconSwitcher(
              child: Icon(
                expanded ? Icons.menu_open_rounded : Icons.menu_rounded,
                key: ValueKey(expanded),
                color: design.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
    if (onToggle == null) {
      return Center(
        child: Semantics(label: appName, child: brand),
      );
    }
    if (box.maxWidth < 160) {
      return Column(
        spacing: CineSpace.spaceXS,
        children: [
          Semantics(label: appName, child: brand),
          button,
        ],
      );
    }
    return Row(
      children: [
        const SizedBox(width: 10),
        brand,
        const SizedBox(width: CineSpace.spaceXS),
        Expanded(
          child: Text(
            appName,
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: design.sectionTitle.copyWith(letterSpacing: 1.1),
          ),
        ),
        button,
      ],
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.tab,
    required this.selected,
    required this.downloads,
    this.channelUnread,
    required this.onTap,
    this.rail = false,
    this.expanded = false,
  });

  final AppTab tab;
  final bool selected;
  final DownloadOverview downloads;
  final ValueListenable<int>? channelUnread;
  final VoidCallback onTap;
  final bool rail;
  final bool expanded;

  @override
  Widget build(BuildContext context) => tab == AppTab.mine
      ? ListenableBuilder(
          listenable: downloads,
          builder: (context, _) => _item(context, downloads.active),
        )
      : tab == AppTab.channels && channelUnread != null
      ? ValueListenableBuilder<int>(
          valueListenable: channelUnread!,
          builder: (context, count, _) => _item(context, count),
        )
      : _item(context, 0);

  Widget _item(BuildContext context, int count) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final ink = selected ? colors.primary : design.textSecondary;
    final icon = selected ? tab.selectedIcon : tab.icon;
    final symbol = SizedBox.square(
      dimension: 22,
      child: Badge(
        isLabelVisible: count > 0,
        backgroundColor: colors.primary,
        textColor: colors.onPrimary,
        textStyle: design.micro,
        offset: Offset(
          Directionality.of(context) == TextDirection.rtl ? -5 : 5,
          -3,
        ),
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 22, maxHeight: 16),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ToggleIconSwitcher(
              child: Text(
                count > 99 ? '99+' : '$count',
                key: ValueKey(count.clamp(0, 100)),
              ),
            ),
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
      style: (rail ? design.cardTitle : design.micro).copyWith(
        color: ink,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final pressable = CinePressable(
      key: ValueKey('nav-${tab.name}'),
      borderRadius: rail ? _railRadius : _navDockRadius,
      hoverColor: rail && !selected ? design.surfaceHover : null,
      expand: true,
      selected: selected,
      mutuallyExclusive: true,
      semanticLabel: count > 0
          ? '${tab.label} · ${(tab == AppTab.channels ? tr('未读 {0}', [count]) : tr('下载中 {0}', [count]))}'
          : tab.label,
      haptic: selected ? CineHaptic.none : CineHaptic.selection,
      onTap: onTap,
      child: rail
          ? Row(
              children: [
                SizedBox(width: 56, child: Center(child: symbol)),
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
                Flexible(
                  child: FittedBox(fit: BoxFit.scaleDown, child: label),
                ),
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
