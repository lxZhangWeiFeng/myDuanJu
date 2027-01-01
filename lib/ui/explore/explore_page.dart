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
import 'explore_grid.dart';
import 'explore_toolbar.dart';
import '../app_scope.dart';
import '../modules/module_uninstall.dart';
import '../search/search_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../components/cine_drama_sliver.dart';
import 'collection_catalog_page.dart';
import 'explore_filters.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/status_view.dart';
import '../widgets/focus_ring.dart';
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
  final _glassOffset = ValueNotifier(0.0);
  final _search = TextEditingController();
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  PageStorageBucket _categoryOffsets = PageStorageBucket();
  String? _revealedSource;
  PageController? _pager;
  (String?, String?)? _pagerSource;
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
    _glassOffset.dispose();
    _search.dispose();
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.feedKey(_explore!.selection)]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh => _paged
      ? _pages[_explore?.feedKey(_explore!.selection)]?.refresh
      : _refreshKey;

  Future<void> refresh() async {
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    await (_activeRefresh?.currentState?.show() ?? _explore?.refresh());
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
    if (id != _explore!.child.id) {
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

  void _open(Drama drama, {bool autoplay = false, bool? directPlay}) =>
      openCatalogEntry(
        context,
        widget.store,
        drama,
        autoplay: autoplay,
        directPlay: directPlay,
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
    final source = explore.source;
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
    if (mounted && value != null && explore.source == source) {
      explore.select(value);
    }
  }

  Future<void> _pickChild(BuildContext anchor) async {
    final explore = _explore!;
    final parent = explore.tab;
    final source = explore.source;
    final id = await showChoicePanel<String>(
      context: anchor,
      title: _tabName(parent),
      options: [
        for (final child in explore.subcategories)
          ChoiceOption(
            child.id,
            child.id == parent.id ? tr('全部') : _tabName(child),
            translate: contentTranslation.active.value ? _tabName(child) : null,
          ),
      ],
      selected: explore.child.id,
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
    _search.clear();
    openSearch(context, widget.store, source, query: query.trim());
  }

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
      _paged = _swipes(form);
      if (!_paged || source == null) _releasePager();
      if (useCineUi(context)) return _cinemaPage(explore);
      if (source == null) {
        final installed = SourceSite.allValues.isNotEmpty;
        final store = widget.store;
        final canManage = store.profile.admin && !store.locked;
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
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
                    autofocus: canManage,
                  ),
                ),
              ],
            ),
          ),
        );
      }
      const inset = televisionInset;
      final parent = explore.tab;
      final hasChildren = explore.showSubcategories;
      final showPrimary =
          explore.groups.isEmpty ||
          explore.tabs.length > 1 ||
          explore.showSubcategories;
      final scrollTabs = !explore.tabs.any((tab) => tab.children.isNotEmpty);
      final tabs = ListenableBuilder(
        listenable: Listenable.merge([
          contentTranslation.active,
          contentTranslation.revision,
        ]),
        builder: (context, _) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: inset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (explore.groups.isNotEmpty)
                    Builder(
                      builder: (anchor) => ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: FocusRing(
                          radius: 999,
                          child: Semantics(
                            label: '${tr('切换分组')} · ${explore.group!.name}',
                            child: TextButton.icon(
                              icon: const Icon(Icons.swap_horiz_rounded),
                              label: Text(
                                explore.group!.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onPressed: () async {
                                final source = explore.source;
                                final value = await showChoicePanel<String>(
                                  context: anchor,
                                  title: tr('切换分组'),
                                  options: [
                                    for (final group in explore.groups)
                                      ChoiceOption(group.id, group.name),
                                  ],
                                  selected: explore.group!.id,
                                  grid: ChoiceGrid.categories,
                                );
                                if (mounted &&
                                    value != null &&
                                    explore.source == source) {
                                  explore.selectGroup(value);
                                }
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (showPrimary)
                    Expanded(
                      child: CategoryTabs<String>(
                        key: _tabsKey,
                        options: [
                          for (final tab in explore.tabs)
                            ChoiceOption(tab.id, _tabLabel(tab)),
                        ],
                        selected: parent.id,
                        showBottomBorder: !hasChildren,
                        onSelected: _selectTab,
                        onShowAll: _pickCategory,
                      ),
                    ),
                ],
              ),
              if (hasChildren)
                CategoryTabs<String>(
                  key: ValueKey((source.id, parent.id)),
                  secondary: true,
                  options: [
                    for (final child in explore.subcategories)
                      ChoiceOption(
                        child.id,
                        child.id == parent.id ? tr('全部') : _tabLabel(child),
                      ),
                  ],
                  selected: explore.child.id,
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
          child: Column(
            children: [
              if (!scrollTabs || explore.feed!.items.isEmpty) tabs,
              Expanded(
                child: _televisionContent(
                  explore,
                  explore.selection,
                  explore.feed!,
                  inset,
                  scrollTabs ? tabs : null,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _cinemaPage(ExploreFeed explore) {
    final source = explore.source;
    final store = widget.store;
    final parent = explore.tab;
    final selection = explore.selection.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          explore.source != source ||
          explore.selection.id != selection) {
        return;
      }
      final scroll = _activeScroll;
      _glassOffset.value =
          (scroll != null && scroll.hasClients ? scroll.offset : 0.0)
              .clamp(0.0, 36.0)
              .toDouble();
    });
    return ExploreBrowser(
      store: store,
      source: source,
      categories: [
        for (final category in explore.tabs)
          CineChoice(
            category.id,
            _tabName(category),
            translate: true,
            group: category.group,
          ),
      ],
      selected: parent.id,
      groups: [
        for (final group in explore.groups) CineChoice(group.id, group.name),
      ],
      selectedGroup: explore.group?.id ?? '',
      onSelectGroup: (id) {
        if (explore.source == source) explore.selectGroup(id);
      },
      subcategories: !explore.showSubcategories
          ? const []
          : [
              for (final child in explore.subcategories)
                CineChoice(
                  child.id,
                  child.id == parent.id ? tr('全部') : _tabName(child),
                  translate: true,
                ),
            ],
      selectedSubcategory: explore.child.id,
      subcategoryTitle: _tabName(parent),
      onSelectSubcategory: _selectChild,
      scrollOffset: _glassOffset,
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
      searchController: _search,
      onSearchSubmitted: source == null
          ? null
          : (query) => _searchSubmitted(source, query),
      onRefresh: refresh,
      content: (top) => _paged && explore.tabs.isNotEmpty
          ? _pagerView(explore, top)
          : PageStorage(
              bucket: _categoryOffsets,
              child: _cinemaGrid(
                explore,
                explore.selection,
                explore.feed!,
                _scroll,
                _refreshKey,
                top,
                explore.feedKey(explore.selection),
                explore.selectedFilters,
              ),
            ),
    );
  }

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  void _releasePager() {
    final pager = _pager;
    if (pager == null) return;
    _pager = null;
    _pagerTarget = null;
    _dragging = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
  }

  PageController _pagerFor(ExploreFeed explore) {
    final source = (explore.source?.id, explore.group?.id);
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    _releasePager();
    _pagerSource = source;
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _pagerView(ExploreFeed explore, double top) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (pager == _pager) _follow(index);
      });
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageStorage(
        bucket: _categoryOffsets,
        child: PageView.builder(
          key: ValueKey((explore.source?.id, explore.group?.id)),
          controller: pager,
          itemCount: pages.length,
          itemBuilder: (context, index) {
            final tab = explore.selectionFor(pages[index]);
            final filters = explore.pageFiltersFor(tab);
            final key = explore.feedKey(tab, filters);
            return _CategoryPage(
              key: ValueKey(key),
              id: key,
              pages: _pages,
              builder: (context, page) => _cinemaGrid(
                explore,
                tab,
                explore.feedOf(tab, filters: filters),
                page.scroll,
                page.refresh,
                top,
                key,
                filters,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _cinemaGrid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey,
    double top,
    String feedKey,
    Map<String, String> filters,
  ) {
    final source = explore.source!;
    final store = widget.store;
    return ExploreGrid(
      scrollKey: PageStorageKey((source.id, feedKey)),
      store: store,
      source: source,
      top: top,
      controller: controller,
      refreshKey: refreshKey,
      feed: feed,
      items: () => explore.itemsIn(tab, filters: filters),
      layout: tab.layout,
      header: tab.id == explore.selection.id && explore.hasFilters
          ? ExploreFilters(explore: explore)
          : null,
      watchedChanges: explore.watchedChanges,
      selected: explore.selection.id == tab.id,
      slow: explore.slow && feed == explore.feed,
      rankOf: (drama) => explore.rankIn(tab, drama),
      resume: () => explore.resumeIn(tab),
      featured: () => explore.featuredIn(tab),
      onRefresh: explore.refresh,
      onOpen: _open,
      onDetail: (drama) => _open(drama, directPlay: false),
      onPlay: (drama) => _open(drama, autoplay: true),
      onMore: (drama) => showSearchDramaActions(context, store, drama),
      onScroll: (offset) {
        if (explore.selection.id == tab.id && explore.source == source) {
          _glassOffset.value = offset.clamp(0.0, 36.0).toDouble();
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
        if (pager == _pager && _pagerTarget == index) _pagerTarget = null;
      }),
    );
  }

  Widget _televisionContent(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    Widget? scrollingTabs,
  ) => feed.items.isEmpty
      ? Column(
          children: [
            if (explore.hasFilters)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: inset),
                child: ExploreFilters(explore: explore),
              ),
            if (feed.note.isNotEmpty)
              Padding(
                padding: EdgeInsets.all(inset),
                child: CineNotice(message: feed.note),
              ),
            Expanded(child: FadeSwitcher(child: _status(explore, feed, inset))),
          ],
        )
      : FadeIn(
          child: _televisionGrid(explore, tab, feed, inset, scrollingTabs),
        );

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
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        padding: EdgeInsets.fromLTRB(inset, 16, inset, 0),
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

  Widget _televisionGrid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    Widget? scrollingTabs,
  ) {
    final layout = feed.layout.isNotEmpty
        ? feed.layout
        : feed.categoryMeta != null && feed.categoryMeta!.layout.isNotEmpty
        ? feed.categoryMeta!.layout
        : tab.layout;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scroll = CustomScrollView(
          key: PageStorageKey((explore.source?.id, tab.id)),
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (scrollingTabs != null)
              SliverPadding(
                padding: const EdgeInsets.only(top: 8),
                sliver: SliverToBoxAdapter(child: scrollingTabs),
              ),
            if (explore.hasFilters)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
                sliver: SliverToBoxAdapter(
                  child: ExploreFilters(explore: explore),
                ),
              ),
            if (feed.note.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 0),
                sliver: SliverToBoxAdapter(
                  child: CineNotice(message: feed.note),
                ),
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
                          padding: EdgeInsets.fromLTRB(inset, 16, inset, 0),
                          child: hero,
                        );
                  return heroSection;
                },
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, 16, inset, 0),
              sliver: ListenableBuilder(
                listenable: explore.watchedChanges,
                builder: (context, _) =>
                    layout.isNotEmpty || feed.hasEntryLayouts
                    ? CineDramaSliver(
                        store: widget.store,
                        items: explore.itemsIn(tab),
                        sourceId: explore.source!.id,
                        layout: layout,
                        rankOf: (drama) => explore.rankIn(tab, drama),
                        autofocus:
                            explore.resumeIn(tab) == null &&
                            explore.featuredIn(tab) == null &&
                            ShellForeground.of(context),
                        onOpen: _open,
                        onMore: (drama) => showSearchDramaActions(
                          context,
                          widget.store,
                          drama,
                        ),
                      )
                    : DramaSliverGrid(
                        width: constraints.maxWidth - inset * 2,
                        phoneLayout: widget.store.phoneListLayout,
                        items: explore.itemsIn(tab),
                        rankOf: (drama) => explore.rankIn(tab, drama),
                        watchedOf: (drama) =>
                            widget.store.watched(drama.id) != null,
                        autofocus:
                            explore.resumeIn(tab) == null &&
                            explore.featuredIn(tab) == null &&
                            ShellForeground.of(context),
                        showScore: tab.id != recommendTab.id,
                        exploreBlur: true,
                        onOpen: _open,
                        onMore: (drama) => showSearchDramaActions(
                          context,
                          widget.store,
                          drama,
                        ),
                      ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, 8, inset, 27),
              sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
            ),
          ],
        );
        return Stack(
          children: [
            AutoLoadMore(
              feed: feed,
              child: PageStorage(bucket: _categoryOffsets, child: scroll),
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
        onDetail: () => _open(drama, directPlay: false),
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
        onDetail: () => _open(drama, directPlay: false),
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
