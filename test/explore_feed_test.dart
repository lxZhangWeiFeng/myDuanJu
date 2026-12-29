import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _ExploreRepository extends FakeRepository {
  AppFailure? recommendationError;
  AppFailure? categoryError;
  final failures = <String, AppFailure>{};
  final pending = <String, Completer<CatalogPage>>{};
  int recommendationCancels = 0;

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    if (categoryError case final error?) throw error;
    return super.categories(source, force: force);
  }

  @override
  Future<void> cancelRecommendations() async {
    recommendationCancels++;
  }

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    final page = await super.recommendations(
      source,
      genre,
      more: more,
      force: force,
    );
    if (recommendationError case final error?) throw error;
    return page;
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String searchScope = '',
    String category = '',
    String lane = '',
    bool force = false,
    Duration? timeout,
  }) async {
    final result = await super.catalog(
      source,
      page: page,
      query: query,
      searchScope: searchScope,
      category: category,
      lane: lane,
      force: force,
      timeout: timeout,
    );
    if (failures[category] case final error?) throw error;
    if (pending[category] case final request?) return request.future;
    return CatalogPage(result.items, page: page, hasMore: page == 1);
  }
}

Future<ExploreFeed> _open(
  FakeRepository repository, [
  Future<void> Function(LocalStore store)? prepare,
]) async {
  final store = await openStore();
  await prepare?.call(store);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

List<String> _titles(ExploreFeed explore) => [
  for (final item in explore.items) item.title,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hongguo opens on picks with the first one featured', () async {
    final explore = await _open(FakeRepository());
    expect(explore.source?.id, 'hongguo');
    expect(
      [for (final tab in explore.tabs) tab.id],
      [recommendTab.id, '', 'short_play', 'local:未分类'],
    );
    expect(explore.recommending, isTrue);
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);
  });

  test('recommendations hydrate from cache and fetch fresh data', () async {
    final repository = FakeRepository()
      ..cachedRecommendationPages['hongguo|find_drama'] = CatalogPage([
        drama('cached', title: '缓存推荐'),
      ]);
    final explore = await _open(repository);

    expect(repository.cachedRecommendationRequests, [
      (source: 'hongguo', genre: SourceCatalog.recommendGenre),
    ]);
    expect(repository.recommendRequests, [(more: false, force: false)]);
    expect(explore.featured?.title, '推荐剧一');
  });

  test('切换分类保留推荐和预加载请求，切换站源才取消', () async {
    final repository = _ExploreRepository();
    final explore = await _open(repository);
    final before = repository.recommendationCancels;
    explore.select('');
    await pumpEventQueue();
    explore.select('short_play');
    expect(repository.recommendationCancels, before);
    expect(repository.catalogPrefetchCancels, isEmpty);
    await explore.store.setSourceEnabled('hongguo', false);
    expect(repository.recommendationCancels, greaterThan(before));
  });

  test('推荐首屏解析失败后使用真实分类的分页和刷新', () async {
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('示例 列表數據解析失敗')
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('home', '首页'),
        CatalogCategory('recent', '最新'),
      ]
      ..failures['home'] = AppFailure('示例 列表数据解析失败');
    final explore = await _open(repository);
    expect(explore.tab.id, 'recent');
    expect(explore.tab.name, '最新');
    expect(explore.feedOf(recommendTab).error, '示例 列表數據解析失敗');
    expect(_titles(explore), ['分类recent']);
    await explore.feed!.loadMore();
    expect(explore.items.map((item) => item.id), [
      'hongguo:recent-1',
      'hongguo:recent-2',
    ]);
    await explore.refresh();
    expect(
      repository.catalogRequests.where((key) => key.contains('|recent|')),
      ['hongguo|recent||1', 'hongguo|recent||2', 'hongguo|recent||1!'],
    );
    expect(repository.recommendRequests, hasLength(1));
  });

  test('不支持空分类时复用已有的分类预加载', () async {
    final pending = Completer<CatalogPage>();
    final repository = _ExploreRepository()
      ..failures[''] = AppFailure('示例 没有分类 ')
      ..pending['short_play'] = pending;
    final explore = await _open(repository);
    expect(explore.recommending, isTrue);
    final category = explore.tabs.firstWhere((tab) => tab.id == 'short_play');
    final target = explore.feedOf(category);
    explore.select('');
    await pumpEventQueue();
    expect(explore.feed!.loading, isTrue);
    pending.complete(CatalogPage([drama('ready')]));
    await pumpEventQueue();
    expect(explore.feed, same(target));
    expect(explore.tab.id, 'short_play');
    expect(
      repository.catalogRequests.where((key) => key.contains('|short_play|')),
      hasLength(1),
    );
  });

  test('推荐有缓存或遇到登录、限流、网络错误时不切换分类', () async {
    for (final error in [
      AppFailure('站源响应超时，请重试'),
      AppFailure('列表数据解析失败', code: 'source_login'),
      AppFailure('列表数据解析失败', code: 'source_blocked'),
      AppFailure('列表数据解析失败', code: 'source_unavailable'),
    ]) {
      final repository = _ExploreRepository()..recommendationError = error;
      final explore = await _open(repository);
      expect(explore.recommending, isTrue);
      expect(explore.feed!.error, error.message);
      expect(repository.catalogRequests, isEmpty);
    }
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('列表数据解析失败')
      ..cachedRecommendationPages['hongguo|find_drama'] = CatalogPage([
        drama('cached'),
      ]);
    final explore = await _open(repository);
    expect(explore.featured?.title, 'cached');
    expect(repository.catalogRequests, isEmpty);
  });

  test('候选分类数量有上限，失败时可重试原推荐', () async {
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('示例 列表数据解析失败')
      ..categoryList = [
        for (var i = 1; i <= 6; i++) CatalogCategory('tab$i', '分类$i'),
      ]
      ..failure = '内容分类无效';
    final explore = await _open(repository);
    expect(repository.catalogRequests, hasLength(3));
    expect(explore.recommending, isTrue);
    expect(explore.feed!.error, '示例 列表数据解析失败');
    repository.recommendationError = null;
    await explore.refresh();
    expect(explore.featured?.title, '推荐剧一');
    expect(explore.feed!.error, isEmpty);
  });

  test('候选分类要求登录或超时后停止尝试，并保留首屏原错误', () async {
    for (final failure in [
      AppFailure('列表数据解析失败', code: 'source_login'),
      AppFailure('列表数据解析失败', retryAt: DateTime(2099)),
      AppFailure('站源响应超时，请重试'),
    ]) {
      final repository = _ExploreRepository()
        ..recommendationError = AppFailure('示例 列表数据解析失败')
        ..categoryList = const [
          CatalogCategory('a', '分类一'),
          CatalogCategory('b', '分类二'),
        ]
        ..failures['a'] = failure;
      final explore = await _open(repository);
      expect(explore.feed!.failure, same(repository.recommendationError));
      expect(repository.catalogRequests, ['hongguo|a||1']);
    }
  });

  test('读取分类失败时停止加载并保留推荐原错误', () async {
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('列表数据解析失败')
      ..categoryError = AppFailure('分类读取失败');
    final explore = await _open(repository);
    expect(explore.feed!.failure, same(repository.recommendationError));
    expect(explore.feed!.loading, isFalse);
    expect(repository.catalogRequests, isEmpty);
  });

  test('首屏回退命中新鲜缓存后从该分类的下一页继续', () async {
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('示例 列表数据解析失败')
      ..cachedPages['hongguo|short_play'] = CatalogPage(
        [drama('saved')],
        page: 3,
        hasMore: true,
        fresh: true,
      );
    final explore = await _open(repository);
    expect(explore.tab.id, 'short_play');
    expect(_titles(explore), ['saved']);
    await explore.feed!.loadMore();
    expect(
      repository.catalogRequests.where((key) => key.contains('|short_play|')),
      ['hongguo|short_play||4'],
    );
  });

  test('回退期间刷新推荐成功后不再切换分类', () async {
    final pending = Completer<CatalogPage>();
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('列表数据解析失败')
      ..pending['short_play'] = pending;
    final explore = await _open(repository);
    repository.recommendationError = null;
    await explore.refresh();
    pending.complete(CatalogPage([drama('late')]));
    await pumpEventQueue();
    expect(explore.recommending, isTrue);
    expect(explore.featured?.title, '推荐剧一');
    expect(explore.feed!.error, isEmpty);
  });

  test('正在尝试的分类返回时不覆盖用户的新选择', () async {
    final pending = Completer<CatalogPage>();
    final repository = _ExploreRepository()
      ..recommendationError = AppFailure('列表数据解析失败')
      ..pending['short_play'] = pending;
    final explore = await _open(repository);
    expect(explore.feed!.loading, isTrue);
    explore.select('');
    pending.complete(CatalogPage([drama('late')]));
    await pumpEventQueue();
    expect(explore.tab.id, '');
    expect(_titles(explore), ['分类']);
  });

  test(
    'watch progress does not invalidate the feed or unchanged badges',
    () async {
      final explore = await _open(FakeRepository());
      var feeds = 0, badges = 0;
      explore.addListener(() => feeds++);
      explore.watchedChanges.addListener(() => badges++);
      await explore.store.saveWatch(watching(drama('w'), episode: 1));
      await explore.store.saveWatch(watching(drama('w'), episode: 2));
      expect(explore.resume?.episode, 2);
      expect(explore.items, hasLength(3));
      expect(feeds, 0);
      expect(badges, 1);
      await explore.store.clearHistory();
      expect(explore.items, hasLength(2));
      expect(badges, 2);
    },
  );

  test('recent watching takes the lead on the first tab only', () async {
    final explore = await _open(
      FakeRepository(),
      (store) => store.saveWatch(watching(drama('w'), episode: 4)),
    );
    expect(explore.resume?.episode, 4);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.resume, isNull);
    expect(_titles(explore), ['分类short_play']);
  });

  test('disabling explore banner hides resume and featured cards', () async {
    final explore = await _open(FakeRepository(), (store) async {
      await store.setExploreBanner(false);
      await store.saveWatch(watching(drama('w'), episode: 4));
    });
    expect(explore.resume, isNull);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(true);
    expect(explore.resume?.episode, 4);

    await explore.store.clearHistory();
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(false);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);
  });

  test(
    'a visited tab comes back with its list, without asking again',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      final picks = explore.feed;
      final requests = repository.recommendRequests.length;

      explore.select('short_play');
      await pumpEventQueue();
      expect(_titles(explore), ['分类short_play']);

      explore.select(recommendTab.id);
      expect(explore.feed, same(picks));
      expect(_titles(explore), ['推荐剧二', '推荐剧三']);
      await pumpEventQueue();
      expect(repository.recommendRequests.length, requests);
    },
  );

  test('refresh forces the current tab only', () async {
    final repository = FakeRepository();
    final explore = await _open(repository);
    await explore.refresh();
    expect(repository.recommendRequests.last, (more: false, force: true));

    explore.select('short_play');
    await pumpEventQueue();
    await explore.refresh();
    expect(
      repository.catalogRequests.where((request) => request.endsWith('!')),
      ['hongguo|short_play||1!'],
    );
  });

  test(
    'neighbors of a loaded tab are fetched ahead on their own lane',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      expect(repository.catalogRequests, ['hongguo|||1']);
      expect(repository.catalogLanes, ['ahead']);

      explore.select('');
      expect(explore.feed!.loading, isFalse);
      expect(_titles(explore), ['分类']);
      await pumpEventQueue();
      expect(repository.catalogRequests, [
        'hongguo|||1',
        'hongguo|short_play||1',
      ]);
      expect(repository.catalogLanes, ['ahead', 'ahead']);
      await explore.refresh();
      expect(repository.catalogLanes.last, isEmpty);
    },
  );

  test('switching to a pending target preserves its prefetch read', () async {
    final pending = Completer<CatalogPage>();
    final repository = _ExploreRepository()..pending[''] = pending;
    final explore = await _open(repository);

    explore.select('');
    expect(repository.catalogRequests, ['hongguo|||1']);
    pending.complete(CatalogPage([drama('all', title: '全部分类')], fresh: true));
    await pumpEventQueue();
    expect(explore.items.single.title, '全部分类');
  });

  test('ranking boards of this source follow all, with their ranks', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
        RankingBoard(id: 'huangdou-all', source: 'huangdou', name: '总榜'),
      ];
    final explore = await _open(repository);
    final tabs = explore.tabs;
    expect(
      [for (final tab in tabs) tab.name],
      ['推荐', '全部', '总热播榜', '真人剧', '未分类'],
    );
    expect(explore.resume, isNull);

    explore.select(tabs[2].id);
    await pumpEventQueue();
    expect(explore.featured, isNull);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
    await explore.feed!.loadMore();
    expect(
      [for (final item in explore.items) explore.rankOf(item)],
      [1, 2, 3, 4],
    );
    await explore.refresh();
    expect(repository.rankingRequests, [
      'hongguo-hot|1',
      'hongguo-hot|2',
      'hongguo-hot|1!',
    ]);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.rankOf(explore.items.single), isNull);
  });

  test('turning the source off moves on, then back when it returns', () async {
    late LocalStore store;
    final explore = await _open(FakeRepository(), (value) async {
      store = value;
    });
    await store.setSourceEnabled('hongguo', false);
    await pumpEventQueue();
    expect(explore.source?.id, allSourcesEnabled ? 'hanxiaoquan' : null);
    expect(explore.feed == null, !allSourcesEnabled);

    await store.setSourceEnabled('hongguo', true);
    await pumpEventQueue();
    expect(explore.source?.id, 'hongguo');
    expect(explore.featured?.title, '推荐剧一');
  });

  test('loaded and updated dramas refresh saved records', () async {
    final repository = FakeRepository();
    late LocalStore store;
    final explore = await _open(repository, (value) async {
      store = value;
      await store.toggleFavorite(drama('r1', title: '旧名'));
    });
    expect(store.favorites.single.title, '推荐剧一');

    repository.catalogUpdates.publish(drama('r2', title: '新名'));
    await pumpEventQueue();
    expect(_titles(explore), ['新名', '推荐剧三']);
  });
}
