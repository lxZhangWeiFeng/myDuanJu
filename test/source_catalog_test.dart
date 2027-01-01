import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _TopicRepository extends FakeRepository {
  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [drama('p$page', source: source, category: '都市')],
        hasMore: true,
        page: page,
      );
}

class _LoadingCatalogRepository extends FakeRepository {
  final library = Completer<CatalogPage>();
  final boards = Completer<List<RankingBoard>>();
  int cacheReads = 0;
  bool requestedCategories = false;

  @override
  Future<CatalogPage> cached(
    String source, {
    String category = '',
    Map<String, String> filters = const {},
    bool transient = false,
  }) {
    cacheReads++;
    return library.future;
  }

  @override
  Future<List<RankingBoard>> rankingBoards() => boards.future;

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) {
    requestedCategories = true;
    return super.categories(source, force: force);
  }
}

class _ProgressiveCatalogRepository extends _LoadingCatalogRepository {
  final remoteCategories = Completer<List<CatalogCategory>>();

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) {
    requestedCategories = true;
    return remoteCategories.future;
  }
}

class _CategoryRepository extends FakeRepository {
  final requests = <Completer<List<CatalogCategory>>>[];
  final forced = <bool>[];

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) {
    final request = Completer<List<CatalogCategory>>();
    requests.add(request);
    forced.add(force);
    return request.future;
  }
}

void main() {
  test('分类 JSON 保留三级、截断第四级并忽略格式不完整的子项', () {
    final category = CatalogCategory.fromJson({
      'id': 'movie',
      'name': '电影',
      'children': [
        {
          'id': 'action',
          'name': '动作',
          'children': [
            {
              'id': 'third',
              'name': '三级',
              'children': [
                {'id': 'fourth', 'name': '第四级'},
              ],
            },
          ],
        },
        null,
        'invalid',
        {'id': 1, 'name': '错误标识'},
        {'id': 'missing'},
      ],
    });
    expect(category.children, hasLength(1));
    expect(category.child('action')?.name, '动作');
    expect(category.child('action')?.children.single.id, 'third');
    expect(category.findDescendant('third')?.children, isEmpty);
    expect(category.maxDepth, 3);
    expect(category.child('third'), isNull);
    expect(category.child('missing'), isNull);
    expect(
      () => category.children.add(const CatalogCategory('new', '新增')),
      throwsUnsupportedError,
    );
    expect(
      () => category.children[0] = const CatalogCategory('changed', '修改'),
      throwsUnsupportedError,
    );
    expect(CatalogCategory.fromJson({'id': 'plain'}).children, isEmpty);
  });

  test('递归目录保留跨父同名子项、三级并排除本地重名分类', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory(
          'movie',
          '电影',
          children: [
            CatalogCategory(
              'modern',
              ' 都市 ',
              children: [CatalogCategory('third', '三级')],
            ),
            CatalogCategory('show', '父级冲突'),
            CatalogCategory('', '全部'),
            CatalogCategory('empty', ' '),
            CatalogCategory('ai', 'AI成人漫剧'),
          ],
        ),
        CatalogCategory(
          'show',
          '剧集',
          children: [
            CatalogCategory('modern', '重复标识'),
            CatalogCategory('show_modern', '都市'),
          ],
        ),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
        drama('3', category: 'AI 漫剧'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), [
      '',
      'movie',
      'show',
      'local:成长',
    ]);
    final movie = catalog.categories[1];
    expect(movie.children.map((item) => item.name), ['都市', 'AI 漫剧']);
    expect(movie.child('modern')?.children.single.id, 'third');
    expect(catalog.categories[2].children.single.id, 'show_modern');
  });

  test('父级标识预先保留，父级去重且同名父级仅在有子项时保留', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory(
          'movie',
          '频道',
          children: [
            CatalogCategory('reserved', '不可占用后续父级'),
            CatalogCategory('shared', '动作'),
            CatalogCategory('shared', '父内重复'),
          ],
        ),
        CatalogCategory(
          'movie',
          '重复父级标识',
          children: [CatalogCategory('ignored', '忽略')],
        ),
        CatalogCategory('reserved', '频道'),
        CatalogCategory(
          'series',
          '频道',
          children: [
            CatalogCategory('shared', '跨父重复标识'),
            CatalogCategory('series_action', '动作'),
          ],
        ),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), ['', 'movie', 'series']);
    expect(catalog.categories[1].children.single.id, 'shared');
    expect(catalog.categories[2].children.single.id, 'series_action');
  });

  test('同名父级过滤无效子项后跳过且不占用子项标识和本地名称', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory(
          'movie',
          '频道',
          children: [CatalogCategory('shared', '动作')],
        ),
        CatalogCategory(
          'empty',
          '频道',
          children: [
            CatalogCategory('', '幽灵'),
            CatalogCategory('shared', '已用'),
            CatalogCategory('reserved', '父级冲突'),
            CatalogCategory('reusable', ' '),
          ],
        ),
        CatalogCategory(
          'series',
          '剧集',
          children: [CatalogCategory('reusable', '成长')],
        ),
        CatalogCategory('reserved', '单级'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '幽灵'),
        drama('2', category: '已用'),
        drama('3', category: '父级冲突'),
        drama('4', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      catalog.categories.map((item) => item.id),
      unorderedEquals([
        '',
        'movie',
        'series',
        'reserved',
        'local:幽灵',
        'local:已用',
        'local:父级冲突',
      ]),
    );
    expect(catalog.categories[2].children.single.id, 'reusable');
  });

  test('远程父子分类统一拒绝非法标识、首尾空白及应用保留前缀', () async {
    final invalidIds = [
      '',
      ' movie',
      'movie ',
      '\tmovie',
      'movie\u3000',
      'app:recommend',
      'app:rank:hot',
      'local:都市',
      'bad|id',
      'bad/id',
      r'bad\id',
      'bad\u0000id',
      'bad\rid',
      'bad\nid',
      List.filled(129, 'a').join(),
      List.filled(43, '剧').join(),
    ];
    final repository = FakeRepository()
      ..categoryList = [
        for (final id in invalidIds.where((id) => id.isNotEmpty))
          CatalogCategory(
            id,
            '非法父级',
            children: const [CatalogCategory('valid_child', '不可抢占')],
          ),
        CatalogCategory(
          'movie',
          '电影',
          children: [
            const CatalogCategory('valid_child', '动作'),
            for (final id in invalidIds) CatalogCategory(id, '非法子项'),
          ],
        ),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), ['', 'movie']);
    expect(catalog.categories[1].children.single.id, 'valid_child');
    expect(catalog.categories[1].children.single.name, '动作');
  });

  test('目录子分类为不可变快照且不随原始列表变化', () async {
    final children = [const CatalogCategory('action', '动作')];
    final repository = FakeRepository()
      ..categoryList = [CatalogCategory('movie', '电影', children: children)];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final snapshot = catalog.categories[1].children;
    children[0] = const CatalogCategory('comedy', '喜剧');
    children.add(const CatalogCategory('modern', '都市'));
    expect(snapshot.single.id, 'action');
    expect(() => snapshot.clear(), throwsUnsupportedError);
    expect(
      () => snapshot[0] = const CatalogCategory('changed', '修改'),
      throwsUnsupportedError,
    );
  });

  test('分类加载中复用请求，失败允许重试，成功后不重复恢复', () async {
    final repository = _CategoryRepository();
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    final first = catalog.loadCategories();
    expect(catalog.loadCategories(), same(first));
    final failed = expectLater(first, throwsStateError);
    repository.requests.single.completeError(StateError('分类加载失败'));
    await failed;
    final retry = catalog.loadCategories();
    repository.requests.last.complete(const [CatalogCategory.all]);
    await retry;
    await catalog.loadCategories();
    expect(repository.forced, [false, false]);
  });

  test('强制刷新后忽略迟到的旧分类', () async {
    final repository = _CategoryRepository();
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    final first = catalog.loadCategories();
    final refresh = catalog.loadCategories(force: true);
    expect(repository.forced, [false, true]);
    repository.requests.last.complete(const [CatalogCategory('new', '新分类')]);
    await refresh;
    repository.requests.first.complete(const [CatalogCategory('old', '旧分类')]);
    await first;
    expect(catalog.categories.map((item) => item.id), ['', 'new']);
  });

  test(
    'local categories and boards notify before remote categories finish',
    () async {
      final repository = _ProgressiveCatalogRepository();
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      var updates = 0;
      final categories = catalog.loadCategories(onUpdated: () => updates++);

      repository.library.complete(
        CatalogPage([drama('local', category: '都市')], fresh: true),
      );
      await pumpEventQueue();
      expect(updates, 1);
      expect(catalog.categories.map((item) => item.id), ['', 'local:都市']);

      repository.boards.complete(const []);
      await pumpEventQueue();
      expect(updates, 2);
      repository.remoteCategories.complete(const [CatalogCategory.all]);
      await categories;
      expect(updates, 2);
    },
  );

  test(
    'the first feed and categories share the pending library read',
    () async {
      final repository = _LoadingCatalogRepository();
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      final firstPage = catalog.cached(CatalogCategory.all);
      final categories = catalog.loadCategories();

      expect(repository.cacheReads, 1);
      expect(repository.requestedCategories, isTrue);
      final item = drama('1', category: '都市');
      repository.library.complete(CatalogPage([item], fresh: true));
      expect((await firstPage).items, [item]);

      repository.boards.complete(const []);
      await categories;
      expect(
        catalog.categories.map((category) => category.id),
        contains('local:都市'),
      );
      await catalog.cached(CatalogCategory.all);
      expect(repository.cacheReads, 2);
    },
  );

  test('categories normalize remote names and add cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('comic', 'AI成人漫剧'),
        CatalogCategory('comic_again', 'AI漫剧'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
        drama('3', category: 'AI 漫剧'),
        drama('4', source: 'huangdou', category: '甜宠'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'comic', 'local:成长', 'local:都市'],
    );
    expect(catalog.categories[2].name, 'AI 漫剧');
  });

  test('cached categories update when a drama changes category', () {
    final catalog = SourceCatalog(FakeRepository(), SourceSite.byId('hongguo'));
    catalog.remember([drama('1', category: '都市')]);
    final categories = catalog.categories;
    catalog.remember([drama('1', category: '都市')]);
    expect(catalog.categories, same(categories));

    catalog.remember([drama('1', category: '成长')]);
    expect(catalog.categories.map((category) => category.id), ['', 'local:成长']);
  });

  test('server topics replace the cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('tag:cate_96', '甜宠'),
        CatalogCategory('tag:cate_1', '都市'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'tag:cate_96', 'tag:cate_1'],
    );
  });

  test('二级 tag 主题同样替代本地缓存主题', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory(
          'movie',
          '电影',
          children: [CatalogCategory('tag:action', '动作')],
        ),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([drama('1', category: '成长')]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(catalog.categories.map((item) => item.id), ['', 'movie']);
    expect(catalog.categories[1].children.single.id, 'tag:action');
  });

  test('a cached topic lists every remembered drama in it', () async {
    final repository = _TopicRepository()
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final topic = catalog.categories.last;
    expect(topic.local, isTrue);

    final page = await catalog.fetch(topic);
    expect(repository.catalogRequests, ['hongguo|||1']);
    expect(
      [for (final item in page.items) item.id],
      ['hongguo:1', 'hongguo:p1'],
    );
    expect(page.hasMore, isTrue);
  });

  test('explicit search retries propagate force to the repository', () async {
    final repository = _TopicRepository();
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.search('retry', scope: 'query');
    await catalog.search('retry', scope: 'query', force: true);
    expect(repository.catalogRequests, [
      'hongguo||retry|1',
      'hongguo||retry|1!',
    ]);
  });

  test('search pages only where the source searches by page', () async {
    final repository = _TopicRepository();
    final huangdou = await SourceCatalog(
      repository,
      const SourceSite('huangdou', '黄豆', '精选短剧'),
    ).search('剧名');
    final hongguo = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).search('剧名', page: 2);
    expect(huangdou.hasMore, isFalse);
    expect(hongguo.hasMore, isTrue);
    expect(repository.catalogRequests, ['huangdou||剧名|1', 'hongguo||剧名|2']);
  });
}
