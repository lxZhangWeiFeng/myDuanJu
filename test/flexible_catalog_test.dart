import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _FlexibleRepository extends FakeRepository {
  final requests =
      <({String category, int page, Map<String, String> filters})>[];
  final categoryRequests = <({String source, bool force})>[];

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    categoryRequests.add((source: source, force: force));
    return super.categories(source, force: force);
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String searchScope = '',
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
    String lane = '',
    bool force = false,
    Duration? timeout,
  }) async {
    requests.add((category: category, page: page, filters: Map.of(filters)));
    return CatalogPage(
      [
        Drama(
          id: '$source:$category:$page:${jsonEncode(filters)}',
          source: source,
          title: '$category:$page',
          category: '分类',
        ),
      ],
      page: page,
      hasMore: page < 3,
      note: '非错误提示',
      layout: 'horizontal',
      categoryMeta: CatalogCategoryMeta(id: category, name: '目录'),
    );
  }
}

Future<ExploreFeed> _open(_FlexibleRepository repository) async {
  final store = await openStore();
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('筛选声明不可变且按值相等，旧条目 JSON 保持无新增空字段', () {
    final first = CatalogFilter('sort', '排序', [
      const CatalogFilterOption('new', '最新'),
    ]);
    final second = CatalogFilter.fromJson({
      'key': 'sort',
      'name': '排序',
      'options': [
        {'value': 'new', 'name': '最新'},
      ],
    });
    expect(first, second);
    expect(first.hashCode, second.hashCode);
    expect(() => first.options.clear(), throwsUnsupportedError);
    final legacy = drama('legacy').toJson();
    for (final field in [
      'remark',
      'kind',
      'layout',
      'open',
      'childCategory',
      'childLayout',
    ]) {
      expect(legacy.containsKey(field), isFalse);
    }
    final collection = Drama.fromJson({
      ...legacy,
      'remark': '作者信息',
      'kind': 'author',
      'layout': 'avatar',
      'open': 'collection',
      'childCategory': 'author:1',
      'childLayout': 'horizontal',
    });
    expect(collection.isCollection, isTrue);
    expect(collection.opensDirectPlay, isFalse);
    final merged = collection.merge(
      Drama(id: collection.id, source: collection.source, title: '新名'),
    );
    expect(merged.toJson()['childCategory'], 'author:1');
    expect(merged.remark, '作者信息');
    expect(Drama.fromJson({...legacy, 'open': 'play'}).opensDirectPlay, isTrue);
  });

  test('无全部的单分类与容器分组保留声明并排除所有层级本地重名', () async {
    final repository = _FlexibleRepository()
      ..categoryList = CatalogCategories([
        const CatalogCategory('only', '唯一分类'),
      ], includeAll: false);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), ['only']);
    expect(catalog.categories, same(catalog.categories));
    final tree = CatalogCategory.fromJson({
      'id': 'root',
      'name': '分组',
      'selectable': false,
      'children': [
        {
          'id': 'tab',
          'name': '主分类',
          'selectable': false,
          'children': [
            {
              'id': 'leaf',
              'name': '内容',
              'children': [
                {'id': 'discard', 'name': '截断'},
              ],
            },
          ],
        },
      ],
    });
    expect(tree.isContainer, isTrue);
    expect(tree.firstSelectable?.id, 'leaf');
    expect(tree.findDescendant('leaf')?.maxDepth, 1);
    expect(tree.maxDepth, 3);
    expect(tree.findDescendant('discard'), isNull);
  });

  test('分组和三级分类记忆恢复，纯容器从不请求目录', () async {
    final filter = CatalogFilter('sort', '排序', [
      const CatalogFilterOption('', '全部'),
      const CatalogFilterOption('new', '最新'),
    ]);
    final repository = _FlexibleRepository()
      ..categoryList = [
        CatalogCategory(
          'group-a',
          '分类',
          selectable: false,
          children: [
            CatalogCategory(
              'primary',
              '频道',
              selectable: false,
              children: [
                CatalogCategory('leaf-a', '同名', filters: [filter]),
                const CatalogCategory('leaf-b', '同名'),
              ],
            ),
          ],
        ),
        const CatalogCategory(
          'group-b',
          '作者',
          selectable: false,
          children: [CatalogCategory('creators', '全部作者', layout: 'avatar')],
        ),
      ];
    final explore = await _open(repository);
    expect(explore.groups.map((item) => item.id), ['group-a', 'group-b']);
    expect(explore.tabs.map((item) => item.id), [recommendTab.id, 'primary']);
    explore.select('primary');
    expect(explore.selection.id, 'leaf-a');
    explore.setFilters({'sort': 'new'});
    await pumpEventQueue();
    final filtered = explore.feed;
    explore.selectChild('leaf-b');
    explore.selectGroup('group-b');
    expect(explore.tab.id, 'creators');
    expect(explore.showSubcategories, isFalse);
    explore.selectGroup('group-a');
    expect(explore.selection.id, 'leaf-b');
    explore.selectChild('leaf-a');
    expect(explore.selectedFilters, {'sort': 'new'});
    expect(explore.feed, same(filtered));
    expect(explore.tabs, same(explore.tabs));
    expect(explore.subcategories, same(explore.subcategories));
    expect(
      repository.requests.where(
        (request) =>
            ['group-a', 'group-b', 'primary'].contains(request.category),
      ),
      isEmpty,
    );
  });

  test('非分组三级容器自动落到叶节点并保留每个二级的叶子记忆', () async {
    final repository = _FlexibleRepository()
      ..categoryList = const [
        CatalogCategory(
          'main',
          '主分类',
          children: [
            CatalogCategory(
              'second',
              '二级',
              selectable: false,
              children: [
                CatalogCategory('one', '内容'),
                CatalogCategory('two', '内容'),
              ],
            ),
          ],
        ),
      ];
    final explore = await _open(repository);
    expect(explore.groups, isEmpty);
    explore.select('main');
    explore.selectChild('second');
    expect(explore.selection.id, 'one');
    expect(explore.leaves.map((item) => item.id), ['one', 'two']);
    explore.selectLeaf('two');
    final selected = explore.feed;
    explore.selectChild('main');
    expect(explore.selection.id, 'main');
    explore.selectChild('second');
    expect(explore.selection.id, 'two');
    expect(explore.feed, same(selected));
    await pumpEventQueue();
    expect(explore.child.id, 'second');
    final beforeReselect = repository.requests.length;
    explore.selectChild('second');
    await pumpEventQueue();
    expect(explore.feed, same(selected));
    expect(explore.selection.id, 'two');
    expect(repository.requests.length, beforeReselect);
    expect(
      repository.requests.where((request) => request.category == 'second'),
      isEmpty,
    );
  });

  test('首个分组保留推荐和榜单，跨组恢复榜单 Feed 与排名', () async {
    final repository = _FlexibleRepository()
      ..boardList = const [
        RankingBoard(id: 'sample-hot', source: 'hongguo', name: '示例榜单'),
        RankingBoard(id: 'other-hot', source: 'other', name: '其他站源'),
      ]
      ..categoryList = const [
        CatalogCategory(
          'group-a',
          '分类',
          selectable: false,
          children: [CatalogCategory('static', '固定分类')],
        ),
        CatalogCategory(
          'group-b',
          '作者',
          selectable: false,
          children: [CatalogCategory('creators', '全部作者')],
        ),
      ];
    final explore = await _open(repository);
    expect(explore.tabs.map((tab) => tab.id), [
      recommendTab.id,
      'app:rank:sample-hot',
      'static',
    ]);
    expect(explore.recommending, isTrue);
    expect(repository.recommendRequests, isNotEmpty);
    explore.select('app:rank:sample-hot');
    await pumpEventQueue();
    final ranked = explore.feed;
    expect(explore.rankOf(explore.items.first), 1);
    explore.selectGroup('group-b');
    expect(explore.tabs.single.id, 'creators');
    expect(explore.showSubcategories, isFalse);
    explore.selectGroup('group-a');
    expect(explore.tab.id, 'app:rank:sample-hot');
    expect(explore.feed, same(ranked));
    expect(explore.rankOf(explore.items.first), 1);
  });

  test('邻页复用仍缓存的筛选，淘汰后只用默认视图且不请求筛选组合', () async {
    final filter = CatalogFilter('tag', '标签', [
      for (var index = 0; index < 30; index++)
        CatalogFilterOption('v$index', '标签$index'),
    ]);
    final repository = _FlexibleRepository()
      ..categoryList = [
        CatalogCategory('remembered', '记忆分类', filters: [filter]),
        CatalogCategory('churn', '其他分类', filters: [filter]),
      ];
    final explore = await _open(repository);
    explore.select('remembered');
    final remembered = explore.selection;
    expect(explore.feedKey(remembered), remembered.id);
    explore.setFilters({'tag': 'v0'});
    await pumpEventQueue();
    final filtered = explore.feed!;
    final filteredKey = explore.feedKey(remembered);
    expect(filteredKey, isNot(remembered.id));
    explore.select('churn');
    await pumpEventQueue();
    final beforeReuse = repository.requests.length;
    final cachedFilters = explore.pageFiltersFor(remembered);
    expect(cachedFilters, {'tag': 'v0'});
    expect(explore.feedKey(remembered, cachedFilters), filteredKey);
    expect(explore.feedOf(remembered, filters: cachedFilters), same(filtered));
    expect(repository.requests.length, beforeReuse);
    for (var index = 0; index < 30; index++) {
      explore.setFilters({'tag': 'v$index'});
      await pumpEventQueue();
    }
    expect(filtered.canLoadMore, isFalse);
    final beforeDefault = repository.requests.length;
    final defaultFilters = explore.pageFiltersFor(remembered);
    expect(defaultFilters, isEmpty);
    expect(explore.feedKey(remembered, defaultFilters), remembered.id);
    expect(
      explore.feedOf(remembered, filters: defaultFilters),
      isNot(same(filtered)),
    );
    expect(repository.requests.length, beforeDefault);
    expect(explore.filtersFor(remembered), {'tag': 'v0'});
    expect(explore.pageFiltersFor(explore.selection), {'tag': 'v29'});
  });

  test('筛选 Feed 保留24个非活跃实例，回收最旧实例并复用最近实例', () async {
    final filter = CatalogFilter('tag', '标签', [
      for (var index = 0; index < 40; index++)
        CatalogFilterOption('v$index', '标签$index'),
    ]);
    final repository = _FlexibleRepository()
      ..categoryList = [
        CatalogCategory('filtered', '筛选目录', filters: [filter]),
      ];
    final explore = await _open(repository);
    explore.select('filtered');
    final feeds = <DramaFeed>[];
    for (var index = 0; index < 30; index++) {
      explore.setFilters({'tag': 'v$index'});
      feeds.add(explore.feed!);
      await pumpEventQueue();
    }
    expect(feeds.first.canLoadMore, isFalse);
    expect(feeds[5].canLoadMore, isTrue);
    expect(feeds.last.canLoadMore, isTrue);
    explore.setFilters({'tag': 'v5'});
    expect(explore.feed, same(feeds[5]));
    explore.setFilters({'tag': 'v0'});
    expect(explore.feed, isNot(same(feeds.first)));
    await pumpEventQueue();
    final before = repository.requests.length;
    explore.setFilters({'tag': 'v0'});
    expect(repository.requests, hasLength(before));
    expect(
      explore.feedKey(explore.selection, {'b': 'two', 'a': 'one'}),
      explore.feedKey(explore.selection, {'a': 'one', 'b': 'two'}),
    );
  });

  test('条目语义和备注更新同步到已保存记录', () async {
    final store = await openStore();
    final original = drama('presentation');
    await store.toggleFavorite(original);
    await store.refreshDrama(
      Drama(
        id: original.id,
        source: original.source,
        title: original.title,
        remark: '备注更新',
        kind: 'video',
        layout: 'horizontal',
        open: 'play',
      ),
    );
    final saved = store.favorites.single;
    expect(saved.remark, '备注更新');
    expect(saved.kind, 'video');
    expect(saved.layout, 'horizontal');
    expect(saved.opensDirectPlay, isTrue);
  });

  test('note 与目录元信息透传，提示不阻塞分页和重试', () async {
    final feed = DramaFeed(
      load: (page, _) async => CatalogPage(
        [drama('$page')],
        page: page,
        hasMore: page < 3,
        note: '提示$page',
        layout: 'avatar',
        categoryMeta: CatalogCategoryMeta(id: 'creator', name: '作者$page'),
      ),
    );
    addTearDown(feed.dispose);
    await feed.reload();
    expect(feed.error, isEmpty);
    expect(feed.canLoadMore, isTrue);
    expect(feed.note, '提示1');
    expect(feed.layout, 'avatar');
    await feed.loadMore();
    expect(feed.items, hasLength(2));
    expect(feed.note, '提示2');
    expect(feed.categoryMeta?.name, '作者2');
    expect(feed.canLoadMore, isTrue);
  });

  test('筛选数据和集合条目不会扩张 SourceCatalog 本地分类', () async {
    final repository = _FlexibleRepository()
      ..categoryList = const [CatalogCategory('static', '固定')];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final categories = catalog.categories;
    await catalog.fetch(categories.last, filters: {'sort': 'new'});
    catalog.remember([
      const Drama(
        id: 'hongguo:collection',
        source: 'hongguo',
        title: '合集',
        category: '不应产生本地分类',
        open: 'collection',
        childCategory: 'author:1',
      ),
    ]);
    expect(catalog.categories, same(categories));
  });

  test('后续页省略元信息时保留首屏布局，重试与刷新各自更新', () async {
    final requested = <int>[];
    var failSecond = true;
    var refreshed = false;
    final feed = DramaFeed(
      load: (page, _) async {
        requested.add(page);
        if (page == 1) {
          return CatalogPage(
            [drama('first')],
            hasMore: true,
            layout: refreshed ? '' : 'avatar',
            categoryMeta: refreshed
                ? null
                : const CatalogCategoryMeta(id: 'creator', name: '作者'),
          );
        }
        final warning = failSecond ? '稍后重试' : '';
        failSecond = false;
        return CatalogPage(
          [drama('page$page')],
          page: page,
          hasMore: page < 3,
          warning: warning,
          note: '提示$page',
          layout: page == 3 ? 'horizontal' : '',
          categoryMeta: page == 3
              ? const CatalogCategoryMeta(id: 'creator', name: '更新')
              : null,
        );
      },
    );
    addTearDown(feed.dispose);
    await feed.reload();
    await feed.loadMore();
    expect(feed.warning, '稍后重试');
    expect(feed.layout, 'avatar');
    expect(feed.categoryMeta?.name, '作者');
    await feed.loadMore();
    expect(requested, [1, 2, 2]);
    expect(feed.layout, 'avatar');
    expect(feed.categoryMeta?.name, '作者');
    expect(feed.items, hasLength(2));
    expect(feed.note, '提示2');
    await feed.loadMore();
    expect(feed.layout, 'horizontal');
    expect(feed.categoryMeta?.name, '更新');
    refreshed = true;
    await feed.reload(force: true);
    expect(feed.layout, isEmpty);
    expect(feed.categoryMeta, isNull);
    expect(feed.items, hasLength(1));
  });

  test('分类删除筛选选项时释放活跃和缓存非法 Feed，保留合法缓存', () async {
    final repository = _FlexibleRepository()
      ..categoryList = CatalogCategories([
        CatalogCategory(
          'filtered',
          '分类',
          filters: [
            CatalogFilter('sort', '排序', const [
              CatalogFilterOption('new', '最新'),
              CatalogFilterOption('hot', '热门'),
              CatalogFilterOption('old', '最早'),
            ]),
          ],
        ),
      ], includeAll: false);
    final explore = await _open(repository);
    explore.select('filtered');
    explore.setFilters({'sort': 'new'});
    await pumpEventQueue();
    final cachedInvalid = explore.feed!;
    explore.setFilters({'sort': 'hot'});
    await pumpEventQueue();
    final cachedValid = explore.feed!;
    explore.setFilters({'sort': 'old'});
    await pumpEventQueue();
    final activeInvalid = explore.feed!;
    repository.categoryList = CatalogCategories([
      CatalogCategory(
        'filtered',
        '分类',
        filters: [
          CatalogFilter('sort', '排序', const [CatalogFilterOption('hot', '热门')]),
        ],
      ),
    ], includeAll: false);
    await explore.refresh();
    await pumpEventQueue();
    expect(explore.selectedFilters, isEmpty);
    expect(explore.feed, isNot(same(activeInvalid)));
    expect(cachedInvalid.canLoadMore, isFalse);
    expect(activeInvalid.canLoadMore, isFalse);
    expect(cachedValid.canLoadMore, isTrue);
    explore.setFilters({'sort': 'hot'});
    expect(explore.feed, same(cachedValid));
    explore.setFilters({'sort': 'new'});
    expect(explore.selectedFilters, isEmpty);
  });

  test('显式全部保留顶层入口，筛选声明更新清除失效选择', () async {
    final repository = _FlexibleRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory(
          'group-a',
          '甲组',
          selectable: false,
          children: [CatalogCategory('a', '甲')],
        ),
        CatalogCategory(
          'group-b',
          '乙组',
          selectable: false,
          children: [CatalogCategory('b', '乙')],
        ),
      ];
    final explore = await _open(repository);
    expect(explore.groups, isEmpty);
    expect(explore.tabs.any((tab) => tab.id.isEmpty), isTrue);
    final filter = CatalogFilter('sort', '排序', [
      const CatalogFilterOption('new', '最新'),
    ]);
    final filteredRepository = _FlexibleRepository()
      ..categoryList = CatalogCategories([
        CatalogCategory('filtered', '分类', filters: [filter]),
      ], includeAll: false);
    final filtered = await _open(filteredRepository);
    filtered.select('filtered');
    filtered.setFilters({'sort': 'new'});
    await pumpEventQueue();
    final previous = filtered.feed;
    filteredRepository.categoryList = CatalogCategories(const [
      CatalogCategory('filtered', '分类'),
    ], includeAll: false);
    await filtered.refresh();
    await pumpEventQueue();
    expect(filtered.selectedFilters, isEmpty);
    expect(filtered.feed, isNot(same(previous)));
  });

  test('FFI 仅在非空时发送 filters，并保留 includeAll false 与响应元信息', () async {
    final requests = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = Map<String, dynamic>.from(jsonDecode(body) as Map);
        requests.add(input);
        return {
          'ok': true,
          'data': input['action'] == 'categories'
              ? {
                  'items': [
                    {'id': 'only', 'name': '唯一分类'},
                  ],
                  'includeAll': false,
                }
              : {
                  'items': [],
                  'hasMore': true,
                  'note': '提示',
                  'layout': 'avatar',
                  'categoryMeta': {'id': 'author:1', 'name': '作者'},
                },
        };
      },
    );
    await repository.catalog('hongguo', category: 'only');
    await repository.cached('hongguo', category: 'only');
    expect(requests.every((input) => !input.containsKey('filters')), isTrue);
    expect(requests.every((input) => !input.containsKey('transient')), isTrue);
    final result = await repository.catalog(
      'hongguo',
      category: 'only',
      filters: {'sort': 'new'},
    );
    await repository.cached(
      'hongguo',
      category: 'only',
      filters: {'sort': 'new'},
    );
    expect(requests[2]['filters'], {'sort': 'new'});
    expect(requests[3]['filters'], {'sort': 'new'});
    expect(result.note, '提示');
    expect(result.categoryMeta?.id, 'author:1');
    await repository.catalog('hongguo', category: 'author:1', transient: true);
    await repository.cached('hongguo', category: 'author:1', transient: true);
    expect(requests[4]['transient'], isTrue);
    expect(requests[5]['transient'], isTrue);
    expect(
      requests.take(4).every((input) => !input.containsKey('transient')),
      isTrue,
    );
    final categories = await repository.categories('hongguo');
    expect(categories, isA<CatalogCategories>());
    expect((categories as CatalogCategories).includeAll, isFalse);
  });

  test('畸形筛选 JSON 过滤非法声明和选项', () {
    final category = CatalogCategory.fromJson({
      'id': 'static',
      'name': '分类',
      'filters': [
        null,
        1,
        'invalid',
        {'key': 1, 'name': '非法', 'options': []},
        {'key': 'bad', 'options': []},
        {'key': 'bad', 'name': '非法', 'options': 'invalid'},
        {
          'key': 'sort',
          'name': '排序',
          'options': [
            null,
            1,
            {},
            {'value': 1, 'name': '非法'},
            {'value': 'new'},
            {'value': 'new', 'name': '最新'},
          ],
        },
      ],
    });
    expect(category.filters, hasLength(1));
    expect(category.filters.single.options, [
      const CatalogFilterOption('new', '最新'),
    ]);
    expect(CatalogFilter.fromJson({'options': null}).options, isEmpty);
    expect(CatalogFilterOption.fromJson({'value': 1}).name, isEmpty);
    expect(CatalogCategory.fromJson({'filters': 'invalid'}).filters, isEmpty);
  });

  test('空分类显式无全部时刷新重拉分类并恢复 Feed', () async {
    final sites = SourceSite.allValues;
    addTearDown(() => SourceSite.install(sites));
    SourceSite.install(const [SourceSite('hongguo', '示例', '')]);
    final repository = _FlexibleRepository()
      ..categoryList = CatalogCategories(const [], includeAll: false);
    final explore = await _open(repository);
    expect(explore.tabs, isEmpty);
    expect(explore.resumeIn(explore.selection), isNull);
    expect(repository.categoryRequests, [(source: 'hongguo', force: false)]);
    await explore.refresh();
    await pumpEventQueue();
    expect(explore.tabs, isEmpty);
    expect(explore.feed, isNotNull);
    expect(repository.categoryRequests, [
      (source: 'hongguo', force: false),
      (source: 'hongguo', force: true),
    ]);
    repository.categoryList = CatalogCategories(const [
      CatalogCategory('recovered', '恢复分类'),
    ], includeAll: false);
    await explore.refresh();
    await pumpEventQueue();
    expect(repository.categoryRequests, [
      (source: 'hongguo', force: false),
      (source: 'hongguo', force: true),
      (source: 'hongguo', force: true),
    ]);
    expect(explore.tabs.where((tab) => !tab.local).single.id, 'recovered');
    expect(explore.selection.id, 'recovered');
    expect(explore.items.single.title, 'recovered:1');
    expect(
      repository.requests.any((request) => request.category == 'recovered'),
      isTrue,
    );
  });

  test('空容器不抢占后代 ID，显式全部的元数据贯通 Feed', () async {
    final filter = CatalogFilter('sort', '排序', const [
      CatalogFilterOption('new', '最新'),
    ]);
    final repository = _FlexibleRepository()
      ..categoryList = [
        CatalogCategory('', '精选', layout: 'horizontal', filters: [filter]),
        const CatalogCategory(
          'shared',
          '无效容器',
          selectable: false,
          children: [CatalogCategory('bad|id', '无效后代')],
        ),
        const CatalogCategory(
          'root',
          '有效父级',
          children: [CatalogCategory('shared', '有效子项')],
        ),
      ];
    final explore = await _open(repository);
    explore.select('');
    expect(explore.selection.name, '精选');
    expect(explore.selection.layout, 'horizontal');
    expect(explore.selection.filters.single, filter);
    expect(explore.tabs.where((tab) => tab.id == 'shared'), isEmpty);
    expect(
      explore.tabs.singleWhere((tab) => tab.id == 'root').children.single.id,
      'shared',
    );
    explore.setFilters({'sort': 'new'});
    await pumpEventQueue();
    expect(explore.selectedFilters, {'sort': 'new'});
    expect(
      repository.requests.any(
        (request) =>
            request.category.isEmpty && request.filters['sort'] == 'new',
      ),
      isTrue,
    );
  });

  test('仅显式全部节点时仍从基础剧库生成本地分类', () async {
    final repository = FakeRepository()
      ..categoryList = const [CatalogCategory('', '精选', layout: 'horizontal')];
    repository.cachedPages['hongguo|'] = CatalogPage([
      drama('local', category: '新分类'),
    ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), ['', 'local:新分类']);
    expect(catalog.categories.first.name, '精选');
  });

  test('首分组容器子项显示续播，其他分组不显示', () async {
    final sites = SourceSite.allValues;
    addTearDown(() => SourceSite.install(sites));
    SourceSite.install(const [SourceSite('hongguo', '示例', '')]);
    final repository = _FlexibleRepository()
      ..categoryList = CatalogCategories(const [
        CatalogCategory(
          'group-a',
          '第一组',
          selectable: false,
          children: [
            CatalogCategory(
              'main',
              '主分类',
              selectable: false,
              children: [CatalogCategory('leaf', '叶子')],
            ),
          ],
        ),
        CatalogCategory(
          'group-b',
          '第二组',
          selectable: false,
          children: [CatalogCategory('other', '其他')],
        ),
      ], includeAll: false);
    final explore = await _open(repository);
    await explore.store.saveWatch(watching(drama('resume')));
    expect(explore.selection.id, 'leaf');
    expect(explore.resumeIn(explore.selection)?.drama.id, 'hongguo:resume');
    explore.selectGroup('group-b');
    expect(explore.resumeIn(explore.selection), isNull);
  });

  test('非活跃推荐页仍从条目列表排除 Hero', () async {
    final repository = _FlexibleRepository();
    final explore = await _open(repository);
    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.recommending, isFalse);
    expect(explore.featuredIn(recommendTab), repository.recommended.first);
    expect(
      explore.itemsIn(recommendTab, filters: const {}),
      repository.recommended.skip(1).toList(),
    );
  });

  test('集合请求独立 lane，退出定向取消不影响父列表或其他集合', () async {
    final requests = <Map<String, dynamic>>[];
    final pending = <String, Completer<Map<String, dynamic>>>{};
    final repository = NativeRepository(
      request: (body) async {
        final input = Map<String, dynamic>.from(jsonDecode(body) as Map);
        requests.add(input);
        if (input['action'] == 'catalog') {
          final completer = Completer<Map<String, dynamic>>();
          pending[input['session'] as String] = completer;
          return completer.future;
        }
        return {'ok': true, 'data': <String, dynamic>{}};
      },
    );
    final reads = [
      repository.catalog('hongguo'),
      repository.catalog(
        'hongguo',
        category: 'author:1',
        lane: 'collection-1',
        transient: true,
      ),
      repository.catalog(
        'hongguo',
        category: 'author:2',
        lane: 'collection-2',
        transient: true,
      ),
    ];
    await pumpEventQueue();
    await repository.cancelCatalog(source: 'hongguo', lane: 'collection-1');
    final cancelled = requests
        .where((input) => input['action'] == 'cancelRead')
        .toList();
    expect(cancelled, hasLength(1));
    expect(
      cancelled.single['session'],
      endsWith(':catalog-hongguo-collection-1'),
    );
    expect(cancelled.single['sequence'], requests[1]['sequence']);
    expect(requests[0]['session'], endsWith(':catalog-hongguo'));
    expect(requests[2]['session'], endsWith(':catalog-hongguo-collection-2'));
    await repository.cancelCatalog(source: 'hongguo');
    expect(requests.last['session'], requests.first['session']);
    for (final completer in pending.values) {
      completer.complete({
        'ok': true,
        'data': {'items': [], 'page': 1, 'hasMore': false},
      });
    }
    await Future.wait(reads);
  });
}
