import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../explore/explore_page.dart';
import '../explore/source_actions.dart';
import '../follow/follow_page.dart';
import '../channels/channels_page.dart';
import '../../telegram_controller.dart';
import '../mine/mine_page.dart';
import '../modules/module_install.dart';
import '../modules/module_update_prompt.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/source_bar.dart';
import 'app_tab.dart';
import 'cinema_shell.dart';

export 'app_tab.dart';

Future<T?> openPage<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(
      context,
      rootNavigator: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.television => true,
        FormFactor.pad || FormFactor.window => false,
      },
    ).push(MaterialPageRoute<T>(builder: builder));

class ShellForeground extends InheritedWidget {
  const ShellForeground({
    super.key,
    required this.foreground,
    required super.child,
  });
  final bool foreground;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.foreground ??
      true;

  @override
  bool updateShouldNotify(ShellForeground oldWidget) =>
      foreground != oldWidget.foreground;
}

class ShellBars extends InheritedNotifier<ValueNotifier<bool>> {
  const ShellBars({super.key, required super.notifier, required super.child});

  static bool shown(BuildContext context) =>
      !isCompactUi(context) ||
      (context
              .dependOnInheritedWidgetOfExactType<ShellBars>()
              ?.notifier
              ?.value ??
          true);
}

class HideOnScroll extends StatelessWidget {
  const HideOnScroll({super.key, required this.alignment, required this.child});
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedAlign(
      alignment: alignment,
      heightFactor: ShellBars.shown(context) ? 1 : 0,
      duration: Motion.of(context, Motion.medium),
      curve: Motion.standard,
      child: child,
    ),
  );
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.store});
  final LocalStore store;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with WidgetsBindingObserver {
  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  final _handlesPop = [for (final _ in AppTab.values) false];
  final _tabFocus = [for (final _ in AppTab.values) FocusNode()];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _followEntry = FocusNode();
  final _mineEntry = FocusNode();
  final _header = FocusNode();
  final _televisionTabs = GlobalKey();
  final _explore = GlobalKey<ExplorePageState>();
  static const _hideThreshold = 48.0;
  final _barsShown = ValueNotifier(true);
  var _scrollAccumulated = 0.0;
  late var _tab = widget.store.canBrowse ? AppTab.explore : AppTab.follow;
  var _headerFocused = false;
  bool _covered = false;
  FocusNode? _lastFocus;
  Timer? _exitWindow;
  Timer? _startupTasks;
  DownloadOverview? _downloads;
  DownloadConverter? _converter;
  MergeQueue? _merges;
  FollowUpdater? _followUpdater;
  TelegramController? _telegram;
  bool _channelsVisited = false;
  final _channels = GlobalKey<ChannelsPageState>();

  NavigatorState? get _navigator => _navigators[_tab.index].currentState;

  bool get canPopCurrentTab => _navigator?.canPop() ?? false;
  bool get canHandleTabBack => canPopCurrentTab || _handlesPop[_tab.index];

  Future<bool> popCurrentTab() async {
    final navigator = _navigator;
    if (navigator == null) return false;
    return navigator.maybePop();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_followFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _startupTasks = Timer(const Duration(milliseconds: 1700), () async {
        if (!mounted) return;
        try {
          await offerRestoredModules(context, widget.store);
        } catch (_) {}
        if (mounted) await checkModuleUpdatesAtStartup(context, widget.store);
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_downloads == null) {
      final overview = DownloadOverview(
        AppScope.of(context).repository,
        widget.store,
      );
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        overview.setForeground(false);
      }
      _downloads = overview;
    }
    if (_telegram == null) {
      final controller = TelegramController(
        AppScope.of(context).repository,
        widget.store,
      );
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        controller.setForeground(false);
      }
      _telegram = controller;
    }
    if (_tab == AppTab.channels && !_channelsVisited) {
      _channelsVisited = true;
      _telegram!.setTabActive(true);
      _telegram!.start();
    }
    _converter ??= DownloadConverter(
      AppScope.of(context).repository,
      _downloads!,
    );
    _merges ??= MergeQueue(AppScope.of(context).repository)
      ..onFinished = _mergeFinished;
    _followUpdater ??= FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
    )..start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _downloads?.setForeground(true);
        _telegram?.setForeground(true);
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _downloads?.setForeground(false);
        _telegram?.setForeground(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_followFocus);
    for (final node in _tabFocus) {
      node.dispose();
    }
    for (final scroll in _tabScrolls) {
      scroll.dispose();
    }
    _followEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _barsShown.dispose();
    _exitWindow?.cancel();
    _startupTasks?.cancel();
    _converter?.dispose();
    _merges?.dispose();
    _downloads?.dispose();
    _followUpdater?.dispose();
    _telegram?.dispose();
    super.dispose();
  }

  List<AppTab> get _tabs => [
    for (final tab in AppTab.values)
      if (switch (tab) {
        AppTab.explore || AppTab.channels => widget.store.canBrowse,
        AppTab.follow || AppTab.mine => true,
      })
        tab,
  ];

  void _select(AppTab tab) {
    if (tab != _tab && !AppScope.of(context).television) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    _barsShown.value = true;
    _scrollAccumulated = 0;
    _telegram?.setTabActive(tab == AppTab.channels);
    if (tab == AppTab.channels && !_channelsVisited) {
      _channelsVisited = true;
      _telegram?.start();
    }
    setState(() => _tab = tab);
  }

  bool _scrolled(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    if (notification is ScrollStartNotification) _scrollAccumulated = 0;
    if (metrics.pixels <= metrics.minScrollExtent + 4) {
      _scrollAccumulated = 0;
      _barsShown.value = true;
    } else if (notification is ScrollUpdateNotification &&
        !metrics.outOfRange) {
      final delta = notification.scrollDelta ?? 0;
      if (delta < 0) {
        _scrollAccumulated = 0;
        _barsShown.value = true;
      } else {
        _scrollAccumulated += delta;
        if (_scrollAccumulated >= _hideThreshold &&
            metrics.extentBefore >
                CineDockSizes.navHeight + CineDockSizes.bottomGap) {
          _barsShown.value = false;
        }
      }
    }
    return false;
  }

  void _tap(AppTab tab) {
    if (tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      return navigator.popUntil((route) => route.isFirst);
    }
    if (tab == AppTab.explore) return _explore.currentState?.reselect();
    if (tab == AppTab.channels) return _channels.currentState?.reselect();
    for (final position in _tabScrolls[tab.index].positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      unawaited(
        Motion.scrollToOffset(context, position, position.minScrollExtent),
      );
    }
  }

  void _mergeFinished(MergeTask task) {
    if (task.state == MergeState.cancelled) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          task.state == MergeState.done
              ? '「${task.fileName}」${task.message}'
              : tr('「{0}」合并失败：{1}', [task.fileName, task.message]),
        ),
      ),
    );
  }

  void _followFocus() {
    final previous = _lastFocus;
    final focused = _lastFocus = FocusManager.instance.primaryFocus;
    final index = _tabFocus.indexWhere((node) => node == focused);
    if (index < 0) return;
    if (previous?.ancestors.contains(_header) ?? false) {
      _select(AppTab.values[index]);
    } else if (index != _tab.index) {
      _tabFocus[_tab.index].requestFocus();
    }
  }

  Future<void> _back() async {
    final navigator = _navigator;
    if (navigator != null && await navigator.maybePop()) return;
    if (!mounted) return;
    final television = AppScope.of(context).television;
    final home = _tabs.first;
    if (_tab == home && (!television || _headerFocused)) {
      _armExit();
      return;
    }
    if (_tab == AppTab.explore) _explore.currentState?.refresh();
    _select(home);
    if (television) _tabFocus[home.index].requestFocus();
  }

  void _armExit() {
    const window = Duration(seconds: 2);
    setState(() {
      _exitWindow = Timer(window, () {
        if (mounted) setState(() => _exitWindow = null);
      });
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(tr('再按一次返回退出应用')), duration: window),
      );
  }

  Widget _root(AppTab tab) => switch (tab) {
    AppTab.explore => ExplorePage(key: _explore, store: widget.store),
    AppTab.follow => FollowPage(
      store: widget.store,
      entryFocus: _followEntry,
      onExitUp: _tabFocus[AppTab.follow.index].requestFocus,
    ),
    AppTab.channels => ChannelsPage(key: _channels, controller: _telegram!),
    AppTab.mine => MinePage(
      store: widget.store,
      downloads: _downloads!,
      converter: _converter!,
      merges: _merges!,
      entryFocus: _mineEntry,
      onExitUp: _tabFocus[AppTab.mine.index].requestFocus,
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.sessionListenable,
      widget.store.sourceListenable,
      widget.store.layoutListenable,
    ]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final television = AppScope.of(context).television;
    final tabs = _tabs;
    final home = tabs.first;
    if (!tabs.contains(_tab)) {
      _tab = home;
      final active = _tab == AppTab.channels;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _telegram?.setTabActive(active);
      });
    }
    final foreground = ModalRoute.of(context)?.isCurrent ?? true;
    final compact = isCompactUi(context);
    final covered = _covered = canPopCurrentTab;
    final stack = IndexedStack(
      index: _tab.index,
      children: [
        for (final tab in AppTab.values)
          if ((tab == AppTab.explore || tab == AppTab.channels) &&
                  !widget.store.canBrowse ||
              tab == AppTab.channels && !_channelsVisited)
            const SizedBox.shrink()
          else
            _TabFade(
              selected: tab == _tab,
              foreground: foreground && tab == _tab,
              child: NotificationListener<NavigationNotification>(
                onNotification: (notification) {
                  _handlesPop[tab.index] = notification.canHandlePop;
                  if (tab == _tab) {
                    final next = canPopCurrentTab;
                    if (_covered != next) setState(() => _covered = next);
                  }
                  return false;
                },
                child: Navigator(
                  key: _navigators[tab.index],
                  routeTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
                  routeDirectionalTraversalEdgeBehavior:
                      TraversalEdgeBehavior.parentScope,
                  onGenerateInitialRoutes: (_, _) => [
                    MaterialPageRoute<void>(
                      builder: (_) => PrimaryScrollController(
                        controller: _tabScrolls[tab.index],
                        child: _root(tab),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
    final pages = ShellForeground(foreground: foreground, child: stack);
    return PopScope(
      canPop:
          _exitWindow != null &&
          _tab == home &&
          !covered &&
          (!television || _headerFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad || FormFactor.window => ShellBars(
          notifier: _barsShown,
          child: CinemaShell(
            store: widget.store,
            compact: compact,
            covered: covered,
            foreground: foreground,
            barsShown: _barsShown,
            tabs: tabs,
            selected: _tab,
            onSelect: _tap,
            downloads: _downloads!,
            channelUnread: _telegram!.unreadCount,
            child: NotificationListener<ScrollNotification>(
              onNotification: compact && !covered ? _scrolled : null,
              child: pages,
            ),
          ),
        ),
        FormFactor.television => Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                if (!covered)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      televisionInset,
                      27,
                      televisionInset,
                      8,
                    ),
                    child: Focus(
                      focusNode: _header,
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) =>
                          setState(() => _headerFocused = focused),
                      onKeyEvent: (_, event) {
                        final entry = switch (_tab) {
                          AppTab.follow => _followEntry,
                          AppTab.mine => _mineEntry,
                          AppTab.explore || AppTab.channels => null,
                        };
                        if (event is KeyUpEvent ||
                            event.logicalKey != LogicalKeyboardKey.arrowDown ||
                            entry?.context == null) {
                          return KeyEventResult.ignored;
                        }
                        revealFocus(entry!);
                        return KeyEventResult.handled;
                      },
                      child: _televisionHeader(),
                    ),
                  ),
                Expanded(child: pages),
              ],
            ),
          ),
        ),
      },
    );
  }

  Widget _televisionHeader() {
    final visibleTabs = _tabs;
    final tabs = Row(
      key: _televisionTabs,
      spacing: 6,
      children: [
        for (final tab in visibleTabs)
          _TelevisionTab(
            tab: tab,
            channelUnread: _telegram!.unreadCount,
            selected: tab == _tab,
            autofocus: tab == visibleTabs.first,
            focusNode: _tabFocus[tab.index],
            onTap: () => _tap(tab),
          ),
      ],
    );
    final store = widget.store;
    if (!store.canBrowse || store.source.isEmpty) {
      return SizedBox(height: 48, child: tabs);
    }
    final source = SourceSite.byId(store.source);
    return SourceBar(
      source: source.name,
      televisionLeading: tabs,
      onSwitchSource: (anchor) => pickSource(anchor, store),
      onOpenSearch: () => openSearch(context, store, source),
    );
  }
}

class _TabFade extends StatelessWidget {
  const _TabFade({
    required this.selected,
    required this.foreground,
    required this.child,
  });
  final bool selected;
  final bool? foreground;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: !selected,
    child: AnimatedOpacity(
      opacity: selected ? 1 : 0,
      duration: selected ? Motion.of(context, Motion.medium) : Duration.zero,
      curve: Motion.enter,
      child: foreground == null
          ? child
          : ShellForeground(foreground: foreground!, child: child),
    ),
  );
}

class _TelevisionTab extends StatelessWidget {
  const _TelevisionTab({
    required this.tab,
    required this.selected,
    required this.channelUnread,
    required this.autofocus,
    required this.focusNode,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final ValueListenable<int> channelUnread;
  final bool autofocus;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      child: FocusPill(
        focusNode: focusNode,
        selected: selected,
        textStyle: theme.textTheme.titleMedium?.copyWith(
          fontSize: 16,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        child: InkWell(
          key: ValueKey('nav-${tab.name}'),
          focusNode: focusNode,
          autofocus: autofocus,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            child: ValueListenableBuilder<int>(
              valueListenable: channelUnread,
              builder: (context, count, _) => Badge(
                isLabelVisible: tab == AppTab.channels && count > 0,
                label: Text(count > 99 ? '99+' : count.toString()),
                child: Text(tab.label),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
