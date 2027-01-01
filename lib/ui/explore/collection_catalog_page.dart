import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_drama_sliver.dart';
import '../detail/detail_page.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_quick_sheet.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/status_view.dart';
import 'explore_grid.dart';

Future<void> openCatalogEntry(
  BuildContext context,
  LocalStore store,
  Drama drama, {
  bool autoplay = false,
  bool? directPlay,
}) {
  if (!store.canBrowse || !store.allowsSource(drama.source)) {
    return Future.value();
  }
  final direct = directPlay ?? drama.opensDirectPlay;
  return openPage<void>(
    context,
    (_) => drama.isCollection
        ? CollectionCatalogPage(store: store, item: drama)
        : DetailPage(
            store: store,
            drama: drama,
            autoplay: autoplay || direct,
            directPlay: direct,
          ),
  );
}

class CollectionCatalogPage extends StatefulWidget {
  const CollectionCatalogPage({
    super.key,
    required this.store,
    required this.item,
  });
  final LocalStore store;
  final Drama item;
  @override
  State<CollectionCatalogPage> createState() => _CollectionCatalogPageState();
}

class _CollectionCatalogPageState extends State<CollectionCatalogPage> {
  static int _requestId = 0;
  final _lane = 'collection-${++_requestId}';
  AppRepository? _repository;
  DramaFeed? _feed;
  final _scroll = ScrollController();
  final _refresh = GlobalKey<PullRefreshState>();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_feed != null) return;
    final repository = _repository = AppScope.of(context).repository;
    final item = widget.item;
    _feed = DramaFeed(
      cached: () => repository.cached(
        item.source,
        category: item.childCategory,
        transient: true,
      ),
      load: (page, force) => repository.catalog(
        item.source,
        category: item.childCategory,
        page: page,
        force: force,
        lane: _lane,
        transient: true,
      ),
    );
    unawaited(_feed!.reload());
  }

  @override
  void dispose() {
    unawaited(
      _repository?.cancelCatalog(source: widget.item.source, lane: _lane),
    );
    _feed?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _open(Drama drama) => openCatalogEntry(context, widget.store, drama);
  void _more(Drama drama) =>
      showDramaQuickActions(context, widget.store, drama);
  Future<void> _reload() => _feed!.reload(force: true);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _feed!,
    builder: (context, _) {
      final feed = _feed!;
      final item = widget.item;
      final meta = feed.categoryMeta;
      final title = meta != null && meta.name.isNotEmpty
          ? meta.name
          : item.title;
      final remark = meta != null && meta.remark.isNotEmpty
          ? meta.remark
          : item.remark;
      final cover = meta != null && meta.cover.isNotEmpty
          ? meta.cover
          : item.cover;
      final avatar =
          item.layout == 'avatar' ||
          item.kind == 'author' ||
          item.kind == 'actor';
      final coverImage = DramaCover(
        drama: Drama(
          id: item.id,
          source: item.source,
          title: title,
          cover: cover,
        ),
        details: false,
        exploreBlur: true,
      );
      final header = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CineSpace.spaceSM,
        children: [
          SizedBox.square(
            dimension: 72,
            child: avatar
                ? ClipOval(child: coverImage)
                : ClipRRect(
                    borderRadius: BorderRadius.circular(
                      CineRadius.radiusPoster,
                    ),
                    child: coverImage,
                  ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CineSpace.spaceXS,
              children: [
                Text(title, style: AppDesign.of(context).sectionTitle),
                if (remark.isNotEmpty)
                  Text(remark, style: AppDesign.of(context).meta),
              ],
            ),
          ),
        ],
      );
      final layout = feed.layout.isNotEmpty
          ? feed.layout
          : meta != null && meta.layout.isNotEmpty
          ? meta.layout
          : item.childLayout;
      return Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              tooltip: tr('刷新'),
              onPressed: feed.loading ? null : _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: useCineUi(context)
              ? ExploreGrid(
                  scrollKey: PageStorageKey((item.source, item.childCategory)),
                  store: widget.store,
                  feed: feed,
                  items: () => feed.items,
                  watchedChanges: widget.store.historyListenable,
                  source: SourceSite.byId(item.source),
                  top: 0,
                  controller: _scroll,
                  refreshKey: _refresh,
                  onRefresh: _reload,
                  onOpen: _open,
                  onDetail: (drama) => openCatalogEntry(
                    context,
                    widget.store,
                    drama,
                    directPlay: false,
                  ),
                  onPlay: (drama) => openCatalogEntry(
                    context,
                    widget.store,
                    drama,
                    autoplay: true,
                  ),
                  onMore: _more,
                  onScroll: (_) {},
                  selected: true,
                  resume: () => null,
                  featured: () => null,
                  header: header,
                  layout: layout,
                )
              : AutoLoadMore(
                  feed: feed,
                  child: PullRefresh(
                    key: _refresh,
                    onRefresh: _reload,
                    child: CustomScrollView(
                      controller: _scroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.all(24),
                          sliver: SliverToBoxAdapter(child: header),
                        ),
                        if (feed.note.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            sliver: SliverToBoxAdapter(
                              child: CineNotice(message: feed.note),
                            ),
                          ),
                        if (feed.items.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: feed.loading
                                ? const Center(
                                    child: CircularProgressIndicator(),
                                  )
                                : StatusView(
                                    title: feed.error.isEmpty
                                        ? tr('这里还没有剧')
                                        : tr('暂时无法加载'),
                                    message: feed.error,
                                    action: tr('刷新'),
                                    onAction: _reload,
                                  ),
                          )
                        else ...[
                          SliverPadding(
                            padding: const EdgeInsets.all(24),
                            sliver: layout.isNotEmpty || feed.hasEntryLayouts
                                ? CineDramaSliver(
                                    store: widget.store,
                                    items: feed.items,
                                    sourceId: item.source,
                                    layout: layout,
                                    autofocus: true,
                                    onOpen: _open,
                                    onMore: _more,
                                  )
                                : SliverLayoutBuilder(
                                    builder: (context, constraints) =>
                                        DramaSliverGrid(
                                          width: constraints.crossAxisExtent,
                                          phoneLayout:
                                              widget.store.phoneListLayout,
                                          items: feed.items,
                                          autofocus: true,
                                          exploreBlur: true,
                                          onOpen: _open,
                                          onMore: _more,
                                        ),
                                  ),
                          ),
                          SliverToBoxAdapter(child: FeedFooter(feed: feed)),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      );
    },
  );
}
