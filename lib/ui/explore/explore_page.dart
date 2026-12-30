import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../android/pages/android_explore_feed.dart';
import '../android/pages/android_explore_page.dart';
import '../shell/shell_metrics.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../modules/module_uninstall.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../widgets/desktop_content.dart';
import '../theme/motion.dart';
import '../detail/detail_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/source_bar.dart';
import '../widgets/status_view.dart';
import 'explore_hero.dart';
import 'source_actions.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage> {
  ExploreFeed? _explore;
  final _scroll = ScrollController();
  final _androidOffset = ValueNotifier(0.0);
  final _search = TextEditingController();
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  PageStorageBucket _categoryOffsets = PageStorageBucket();
  String? _revealedSource;
  PageController? _pager;
  String? _pagerSource;
  int? _pagerTarget;
  bool _paged = false;
  bool _dragging = false;
  bool _uninstallingSource = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _explore ??= ExploreFeed(AppScope.of(context).repository, widget.store);
  }

  @override
  void dispose() {
    _explore?.dispose();
    _pager?.dispose();
    _scroll.dispose();
    _androidOffset.dispose();
    _search.dispose();
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.selection.id]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh =>
      _paged ? _pages[_explore?.selection.id]?.refresh : _refreshKey;

  Future<void> refresh() async {
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await _explore?.refresh();
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
    if (scroll.offset <= 0) {
      unawaited(_activeRefresh?.currentState?.show());
      return;
    }
    _returnToTop(scroll);
  }

  void _selectTab(String id) {
    if (id != _explore!.tab.id) {
      _explore!.select(id);
      return;
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    _returnToTop(scroll);
  }

  void _selectChild(String id) {
    if (id != _explore!.selection.id) {
      _explore!.selectChild(id);
      return;
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    _returnToTop(scroll);
  }

  void _returnToTop(ScrollController scroll) {
    unawaited(Motion.scrollToOffset(context, scroll.position, 0));
  }

  void _open(Drama drama, {bool autoplay = false}) => openPage<void>(
    context,
    (_) => DetailPage(store: widget.store, drama: drama, autoplay: autoplay),
  );

  String _tabName(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id || tab.id == recommendTab.id
      ? tr(tab.name)
      : tab.name;

  String? _tabTranslation(CatalogCategory tab) =>
      contentTranslation.active.value
      ? contentTranslation.lookup(_tabName(tab))
      : null;

  String _tabLabel(CatalogCategory tab) {
    final name = _tabName(tab);
    final english = _tabTranslation(tab);
    return english == null ? name : '$name · $english';
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in explore.tabs)
          ChoiceOption(
            tab.id,
            _tabName(tab),
            translate: contentTranslation.active.value ? _tabName(tab) : null,
          ),
      ],
      selected: explore.tab.id,
      grid: ChoiceGrid.categories,
    );
    if (value != null) explore.select(value);
  }

  Future<void> _pickChild(BuildContext anchor) async {
    final explore = _explore!;
    final parent = explore.tab;
    final source = explore.source;
    final id = await showChoicePanel<String>(
      context: anchor,
      title: _tabName(parent),
      options: [
        ChoiceOption(parent.id, tr('全部')),
        for (final child in parent.children)
          ChoiceOption(
            child.id,
            _tabName(child),
            translate: contentTranslation.active.value ? _tabName(child) : null,
          ),
      ],
      selected: explore.selection.id,
      grid: ChoiceGrid.categories,
    );
    if (mounted &&
        id != null &&
        explore.source == source &&
        explore.tab.id == parent.id) {
      explore.selectChild(id);
    }
  }

  void _searchSubmitted(SourceSite source, String query) {
    if (query.trim().isEmpty) return;
    _search.clear();
    openSearch(context, widget.store, source, query: query);
  }

  Widget _phoneLayoutButton(String sourceId) => ListenableBuilder(
    listenable: Listenable.merge([
      CoverAspectCache.instance.sourceChanges,
      widget.store.layoutListenable,
    ]),
    builder: (context, _) {
      final layout = phoneLayoutForAspect(
        widget.store.phoneListLayout,
        CoverAspectCache.instance.aspectForSource(sourceId),
      );
      final (icon, label) = switch (layout) {
        PhoneListLayout.threeColumns => (Icons.grid_on_rounded, tr('三列海报')),
        PhoneListLayout.twoColumns => (Icons.grid_view_rounded, tr('两列海报')),
        PhoneListLayout.cards => (Icons.view_agenda_outlined, tr('单列大图')),
      };
      return BarButton(
        icon: icon,
        tooltip: '${tr('手机列表布局')} · $label',
        onPressed: () => _cyclePhoneLayout(layout),
      );
    },
  );

  Future<void> _cyclePhoneLayout(PhoneListLayout layout) async {
    HapticFeedback.selectionClick();
    final layouts = PhoneListLayout.values;
    final current = layouts.indexOf(layout);
    final next = layouts[(current + 1) % layouts.length];
    try {
      await widget.store.setPhoneListLayout(next);
    } catch (failure) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$failure')));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _explore!,
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      if (source?.id != _revealedSource) {
        _revealedSource = source?.id;
        _categoryOffsets = PageStorageBucket();
      }
      final form = AppScope.formFactorOf(context);
      final television = form == FormFactor.television;
      final desktop = form == FormFactor.window;
      if (isAndroidUi(context)) {
        _paged = true;
        return _androidPage(explore);
      }
      _paged = _swipes(form);
      if (source == null) {
        final installed = SourceSite.allValues.isNotEmpty;
        final store = widget.store;
        final canManage = store.profile.admin && !store.locked;
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (!television) PageHeader(title: tr('发现')),
                Expanded(
                  child: StatusView(
                    title: installed ? tr('暂无可用站源') : tr('还没有安装站源'),
                    message: installed
                        ? canManage
                              ? tr('请在 我的 › 模块 中开启站源。')
                              : tr('请联系管理员开放站源权限。')
                        : canManage
                        ? tr('站源以模块的形式提供，请在 我的 › 模块 安装。')
                        : tr('请联系管理员安装站源模块。'),
                    icon: installed
                        ? Icons.public_off_rounded
                        : Icons.extension_off_rounded,
                    action: canManage ? tr('管理站源') : null,
                    onAction: canManage
                        ? () => openSourceManager(context, store)
                        : null,
                    autofocus: television && canManage,
                  ),
                ),
              ],
            ),
          ),
        );
      }
      final inset = switch (form) {
        FormFactor.phone => 16.0,
        FormFactor.pad || FormFactor.window => 24.0,
        FormFactor.television => televisionInset,
      };
      final parent = explore.tab;
      final hasChildren = parent.children.isNotEmpty;
      final scrollTabs =
          television && !explore.tabs.any((tab) => tab.children.isNotEmpty);
      final tabs = ListenableBuilder(
        listenable: Listenable.merge([
          contentTranslation.active,
          contentTranslation.revision,
        ]),
        builder: (context, _) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: form == FormFactor.phone ? 0 : inset,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CategoryTabs<String>(
                key: _tabsKey,
                options: [
                  for (final tab in explore.tabs)
                    ChoiceOption(tab.id, _tabLabel(tab)),
                ],
                selected: parent.id,
                pager: _paged ? _pagerFor(explore) : null,
                showBottomBorder: !hasChildren,
                onSelected: _selectTab,
                onShowAll: _pickCategory,
              ),
              if (hasChildren)
                CategoryTabs<String>(
                  key: ValueKey((source.id, parent.id)),
                  secondary: true,
                  options: [
                    ChoiceOption(parent.id, tr('全部')),
                    for (final child in parent.children)
                      ChoiceOption(child.id, _tabLabel(child)),
                  ],
                  selected: explore.selection.id,
                  showAllTooltip: '${_tabName(parent)} · ${tr('全部分类')}',
                  onSelected: _selectChild,
                  onShowAll: _pickChild,
                ),
            ],
          ),
        ),
      );
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final margin = desktopContentMargin(
                context,
                constraints.maxWidth,
              );
              final headerPadding = EdgeInsets.symmetric(horizontal: margin);
              return Column(
                children: [
                  if (!television)
                    Padding(
                      padding: headerPadding,
                      child: HideOnScroll(
                        alignment: Alignment.bottomCenter,
                        child: ListenableBuilder(
                          listenable: Listenable.merge([
                            widget.store.searchListenable,
                            widget.store.appearanceListenable,
                          ]),
                          builder: (context, _) => SourceBar(
                            source: source.name,
                            searchController: _search,
                            recentSearches: widget.store.recentSearches,
                            onForgetSearch: (query) => widget.store
                                .forgetSearch(query)
                                .catchError((Object _) {}),
                            onSwitchSource: (anchor) =>
                                pickSource(anchor, widget.store),
                            onOpenSearch: () =>
                                openSearch(context, widget.store, source),
                            onSearchSubmitted: (query) =>
                                _searchSubmitted(source, query),
                            leading: [
                              if (widget.store.blurCoversButton)
                                if (CoverBlurScope.of(context) case final blur?)
                                  BarButton(
                                    icon: blur.mode != CoverBlur.off
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded,
                                    tooltip: blur.mode != CoverBlur.off
                                        ? tr('显示封面')
                                        : tr('模糊封面'),
                                    onPressed: blur.onToggle,
                                  ),
                            ],
                            actions: [
                              if (AppScope.isMobilePhone(context))
                                _phoneLayoutButton(source.id),
                              if (desktop)
                                BarButton(
                                  icon: Icons.refresh_rounded,
                                  tooltip: tr('刷新'),
                                  onPressed: explore.refresh,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!scrollTabs || explore.feed!.items.isEmpty)
                    Padding(padding: headerPadding, child: tabs),
                  Expanded(
                    child: _paged
                        ? _pagerView(explore, inset)
                        : _content(
                            explore,
                            explore.selection,
                            explore.feed!,
                            inset + margin,
                            television,
                            scrollTabs ? tabs : null,
                            _scroll,
                            _refreshKey,
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );

  Widget _androidPage(ExploreFeed explore) {
    final source = explore.source;
    final store = widget.store;
    final parent = explore.tab;
    final selection = explore.selection.id;
    final inset = cinePageInset(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          explore.source != source ||
          explore.selection.id != selection) {
        return;
      }
      final scroll = _activeScroll;
      _androidOffset.value =
          (scroll != null && scroll.hasClients ? scroll.offset : 0.0)
              .clamp(0.0, 36.0)
              .toDouble();
    });
    return AndroidExplorePage(
      store: store,
      source: source,
      categories: [
        for (final category in explore.tabs)
          CineChoice(category.id, _tabName(category), translate: true),
      ],
      selected: parent.id,
      subcategories: parent.children.isEmpty
          ? const []
          : [
              CineChoice(parent.id, tr('全部')),
              for (final child in parent.children)
                CineChoice(child.id, _tabName(child), translate: true),
            ],
      selectedSubcategory: selection,
      subcategoryTitle: _tabName(parent),
      onSelectSubcategory: _selectChild,
      scrollOffset: _androidOffset,
      onPickSource: () => pickSource(context, store),
      onSourceActions: source != null && store.profile.admin && !store.locked
          ? () => openSourceQuickActions(context, store, source)
          : null,
      onOpenSearch: source == null
          ? null
          : () => openSearch(context, store, source),
      onLayoutChanged: _cyclePhoneLayout,
      onSelect: _selectTab,
      onManage: store.profile.admin && !store.locked
          ? () => openSourceManager(context, store)
          : null,
      content: (top) => _pagerView(explore, inset, androidTop: top),
    );
  }

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(ExploreFeed explore) {
    final source = explore.source?.id;
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _pagerSource = source;
    _pagerTarget = null;
    _dragging = false;
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double inset, {double? androidTop}) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageStorage(
        bucket: _categoryOffsets,
        child: PageView.builder(
          key: ValueKey(explore.source?.id),
          controller: pager,
          itemCount: pages.length,
          itemBuilder: (context, index) {
            final tab = explore.selectionFor(pages[index]);
            return _CategoryPage(
              key: ValueKey(tab.id),
              id: tab.id,
              pages: _pages,
              builder: (context, page) {
                final feed = explore.feedOf(tab);
                if (androidTop != null) {
                  return _androidFeed(explore, tab, feed, page, androidTop);
                }
                final warm = page.warm ??= feed.items.isNotEmpty;
                return _content(
                  explore,
                  tab,
                  feed,
                  inset,
                  false,
                  null,
                  page.scroll,
                  page.refresh,
                  fade: !warm,
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _androidFeed(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    _CategoryPageState page,
    double top,
  ) {
    final source = explore.source!;
    final store = widget.store;
    return AndroidExploreFeed(
      scrollKey: PageStorageKey((source.id, tab.id)),
      store: store,
      source: source,
      top: top,
      controller: page.scroll,
      refreshKey: page.refresh,
      feed: feed,
      items: () => explore.itemsIn(tab),
      watchedChanges: explore.watchedChanges,
      selected: explore.selection.id == tab.id,
      slow: explore.slow && feed == explore.feed,
      rankOf: (drama) => explore.rankIn(tab, drama),
      resume: () => explore.resumeIn(tab),
      featured: () => explore.featuredIn(tab),
      onRefresh: explore.refresh,
      onOpen: _open,
      onPlay: (drama) => _open(drama, autoplay: true),
      onMore: (drama) => showSearchDramaActions(context, store, drama),
      onScroll: (offset) {
        if (explore.selection.id == tab.id && explore.source == source) {
          _androidOffset.value = offset.clamp(0.0, 36.0).toDouble();
        }
      },
      onSwitchSource: !_uninstallingSource && store.sources.length > 1
          ? () => pickSource(context, store)
          : null,
      onUninstall: !_uninstallingSource && store.profile.admin && !store.locked
          ? () => _uninstallSource(source)
          : null,
    );
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _dragging = true;
      _pagerTarget = null;
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      final explore = _explore!;
      final page = _pager?.page?.round();
      final pages = explore.tabs;
      if (page != null && page >= 0 && page < pages.length) {
        explore.select(pages[page].id);
      }
    }
    return false;
  }

  void _follow(int index) {
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _dragging) return;
    final page = pager.page;
    if (page == null || _pagerTarget == index) return;
    if ((page - index).abs() < .01) return;
    _pagerTarget = index;
    unawaited(
      Motion.pageToIndex(context, pager, index).whenComplete(() {
        if (_pagerTarget == index) _pagerTarget = null;
      }),
    );
  }

  Widget _content(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    Widget? scrollingTabs,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey, {
    bool fade = true,
  }) {
    if (feed.items.isEmpty) {
      return FadeSwitcher(child: _status(explore, feed, inset));
    }
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return FadeIn(
      enabled: fade,
      child: _grid(
        explore,
        tab,
        feed,
        inset,
        television,
        scrollingTabs,
        phone,
        desktop,
        scroll,
        refreshKey,
      ),
    );
  }

  Future<void> _uninstallSource(SourceSite source) async {
    if (_uninstallingSource ||
        !widget.store.profile.admin ||
        widget.store.locked ||
        !widget.store.allowsSource(source.id)) {
      return;
    }
    setState(() => _uninstallingSource = true);
    try {
      await uninstallSourcesWithConfirm(context, widget.store, [source]);
    } finally {
      if (mounted) setState(() => _uninstallingSource = false);
    }
  }

  Widget _status(ExploreFeed explore, DramaFeed feed, double inset) {
    final slow = explore.slow && feed == explore.feed;
    if (feed.loading && !slow) {
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
        phoneLayout: widget.store.phoneListLayout,
        sourceId: _explore?.source?.id,
      );
    }
    if (slow || feed.error.isNotEmpty) {
      final source = explore.source;
      return StatusView(
        key: ValueKey(slow ? 'slow' : 'error'),
        title: slow ? tr('仍在加载站源') : tr('暂时无法加载'),
        message: slow ? tr('正在等待站源响应，请稍候。') : feed.error,
        icon: slow ? Icons.hourglass_top_rounded : Icons.cloud_off_rounded,
        action: slow ? null : tr('重试'),
        onAction: slow ? null : () => feed.reload(force: true),
        secondaryActions: [
          if (widget.store.sources.length > 1)
            StatusAction(
              label: tr('切换站源'),
              icon: Icons.public_rounded,
              onPressed: _uninstallingSource
                  ? null
                  : (anchor) => pickSource(anchor, widget.store),
            ),
          if (!slow &&
              source != null &&
              widget.store.profile.admin &&
              !widget.store.locked)
            StatusAction(
              label: tr('卸载此站源'),
              icon: Icons.delete_outline_rounded,
              destructive: true,
              onPressed: _uninstallingSource
                  ? null
                  : (_) => _uninstallSource(source),
            ),
        ],
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: tr('这里还没有剧'),
      message: tr('换一个分类看看'),
      icon: Icons.inbox_outlined,
      action: tr('刷新'),
      onAction: () => feed.reload(force: true),
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    Widget? scrollingTabs,
    bool phone,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scroll = CustomScrollView(
          key: PageStorageKey((explore.source?.id, tab.id)),
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (scrollingTabs != null)
              SliverPadding(
                padding: const EdgeInsets.only(top: 8),
                sliver: SliverToBoxAdapter(child: scrollingTabs),
              ),
            SliverToBoxAdapter(
              child: ListenableBuilder(
                listenable: widget.store.historyListenable,
                builder: (context, _) {
                  final hero = _hero(explore, tab);
                  final heroSection = hero == null
                      ? const SizedBox(
                          key: ValueKey('none'),
                          width: double.infinity,
                        )
                      : Padding(
                          key: hero.key,
                          padding: EdgeInsets.fromLTRB(
                            inset,
                            phone ? 12 : 16,
                            inset,
                            0,
                          ),
                          child: hero,
                        );
                  return television
                      ? heroSection
                      : AnimatedSize(
                          key: ValueKey(tab.id),
                          duration: Motion.of(context, Motion.long),
                          curve: Motion.enter,
                          alignment: Alignment.topCenter,
                          clipBehavior: Clip.none,
                          child: FadeSwitcher(
                            alignment: Alignment.topCenter,
                            child: heroSection,
                          ),
                        );
                },
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
              sliver: ListenableBuilder(
                listenable: explore.watchedChanges,
                builder: (context, _) => DramaSliverGrid(
                  width: constraints.maxWidth - inset * 2,
                  phoneLayout: widget.store.phoneListLayout,
                  items: explore.itemsIn(tab),
                  rankOf: (drama) => explore.rankIn(tab, drama),
                  watchedOf: (drama) => widget.store.watched(drama.id) != null,
                  autofocus:
                      television &&
                      explore.resumeIn(tab) == null &&
                      explore.featuredIn(tab) == null &&
                      ShellForeground.of(context),
                  showScore: tab.id != recommendTab.id,
                  exploreBlur: true,
                  onOpen: _open,
                  onMore: (drama) =>
                      showSearchDramaActions(context, widget.store, drama),
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television
                    ? 27
                    : ShellMetrics.maybeOf(context)?.bottomClearance ??
                          16 + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
            ),
          ],
        );
        return Stack(
          children: [
            AutoLoadMore(
              feed: feed,
              child: PageStorage(
                bucket: _categoryOffsets,
                child: television
                    ? scroll
                    : PullRefresh(
                        key: refreshKey,
                        onRefresh: explore.refresh,
                        child: scroll,
                      ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  excluding: !feed.loading,
                  child: AnimatedOpacity(
                    opacity: feed.loading ? 1 : 0,
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    child: TickerMode(
                      enabled: feed.loading,
                      child: const LinearProgressIndicator(minHeight: 2),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget? _hero(ExploreFeed explore, CatalogCategory tab) {
    if (explore.resumeIn(tab) case final entry?) {
      final drama = entry.drama;
      final total = drama.episodes;
      final next = entry.finished && entry.episode < total
          ? entry.episode + 1
          : entry.episode;
      return ExploreHero(
        key: ValueKey(('resume', drama.id)),
        drama: drama,
        kicker: tr('继续观看'),
        meta: total > 0
            ? tr('看到第 {0} 集 · 共 {1} 集', [entry.episode, total])
            : tr('看到第 {0} 集', [entry.episode]),
        progress: total > 0 ? entry.episode / total : null,
        action: tr('继续第 {0} 集', [next]),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    if (explore.featuredIn(tab) case final drama?) {
      return ExploreHero(
        key: ValueKey(('featured', drama.id)),
        drama: drama,
        kicker: tr('今日推荐'),
        meta: [
          if (drama.category.isNotEmpty) drama.category,
          if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
        ].join(' · '),
        action: tr('立即观看'),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    return null;
  }
}

class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    super.key,
    required this.id,
    required this.pages,
    required this.builder,
  });
  final String id;
  final Map<String, _CategoryPageState> pages;
  final Widget Function(BuildContext context, _CategoryPageState page) builder;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage> {
  final scroll = ScrollController();
  final refresh = GlobalKey<PullRefreshState>();
  bool? warm;

  @override
  void initState() {
    super.initState();
    widget.pages[widget.id] = this;
  }

  @override
  void dispose() {
    if (identical(widget.pages[widget.id], this)) {
      widget.pages.remove(widget.id);
    }
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}
