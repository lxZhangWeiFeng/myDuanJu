import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _source = 'py_fixture';
const _movies = CatalogCategory('7', '电影');
const _series = CatalogCategory('8', '剧集');

CatalogPage _home(String id, {bool fresh = false, String tab = '7'}) =>
    CatalogPage.fromJson({
      'items': [drama(id, source: _source, category: '电影').toJson()],
      'categories': [
        {'id': '', 'name': '全部'},
        {'id': tab, 'name': '电影'},
        {'id': '8', 'name': '剧集'},
      ],
      'hasMore': true,
      'fresh': fresh,
    });

class _PythonRepository extends FakeRepository {
  int cacheReads = 0;
  Completer<CatalogPage>? pendingCache;
  Completer<List<CatalogCategory>>? pendingCategories;
  final categoryForces = <bool>[];
  final cancelled = <String>[];
  final timeouts = <Duration?>[];
  final pending = <String, Completer<CatalogPage>>{};

  int get categoryRequests => categoryForces.length;

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    if (source != _source) return const [];
    categoryForces.add(force);
    if (pendingCategories case final request?) return request.future;
    return categoryList;
  }

  @override
  Future<void> cancelCatalog({String source = ''}) async {
    if (source.isNotEmpty) cancelled.add(source);
  }

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) {
    cacheReads++;
    return pendingCache?.future ?? super.cached(source, category: category);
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
    catalogRequests.add('$category/$page${force ? '!' : ''}');
    catalogLanes.add(lane);
    timeouts.add(timeout);
    final request = pending.remove(category);
    if (request != null) return request.future;
    if (category.isEmpty && page == 1) {
      return _home(force ? 'refreshed' : 'home');
    }
    return CatalogPage([drama('$category-$page', source: source)], page: page);
  }
}

Future<ExploreFeed> _open(_PythonRepository repository) async {
  final store = await openStore();
  await store.setSource(_source);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = SourceSite.allValues;
    addTearDown(() => SourceSite.install(previous));
    SourceSite.install([
      ...previous,
      SourceSite.fromJson({
        'id': _source,
        'name': 'Python',
        'available': true,
        'python': true,
        'adult': true,
      }),
    ]);
  });

  test('Python 首页和分类一次返回，翻页和显式刷新各走当前请求', () async {
    final repository = _PythonRepository();
    final explore = await _open(repository);
    expect(explore.source!.python, isTrue);
    expect(explore.tabs.map((e) => e.id), ['', '7', '8']);
    expect(explore.items.single.title, 'home');
    expect(repository.cacheReads, 1);
    expect(repository.categoryRequests, 0);
    expect(repository.timeouts.single, const Duration(seconds: 40));
    explore.feedOf(_movies);
    explore.feedOf(_series);
    await pumpEventQueue();
    expect(repository.catalogRequests, ['/1']);
    await explore.feed!.loadMore();
    expect(explore.items.map((e) => e.title), ['home', '-2']);
    await explore.refresh();
    expect(explore.items.single.title, 'refreshed');
    expect(repository.catalogRequests, ['/1', '/2', '/1!']);
    expect(repository.timeouts, [
      const Duration(seconds: 40),
      null,
      const Duration(seconds: 50),
    ]);
    expect(repository.catalogLanes.toSet(), {''});
    expect(repository.categoryRequests, 0);
  });

  test('主动刷新 Python 子分类时，先加载片单再更新分类栏', () async {
    final categories = Completer<List<CatalogCategory>>();
    final repository = _PythonRepository()..pendingCategories = categories;
    final explore = await _open(repository);
    explore.select('7');
    await pumpEventQueue();
    expect(repository.categoryRequests, 0);

    final page = repository.pending['7'] = Completer<CatalogPage>();
    final refresh = explore.refresh();
    expect(repository.catalogRequests.last, '7/1!');
    expect(repository.timeouts.last, const Duration(seconds: 50));
    expect(repository.categoryRequests, 0);
    page.complete(
      CatalogPage([drama('updated', source: _source)], hasMore: true),
    );
    await refresh;
    expect(explore.items.single.title, 'updated');
    expect(repository.categoryForces, [true]);
    expect(explore.tabs.map((tab) => tab.id), contains('8'));
    await explore.feed!.loadMore();
    expect(repository.catalogRequests.last, '7/2');

    categories.complete(const [
      CatalogCategory.all,
      CatalogCategory('7', '电影频道'),
      CatalogCategory('9', '纪录片'),
    ]);
    await pumpEventQueue();
    expect(explore.tab.name, '电影频道');
    expect(explore.tabs.where((tab) => !tab.local).map((tab) => tab.id), [
      '',
      '7',
      '9',
    ]);
  });

  test('刷新 Python 子分类期间切源，旧片单完成后不再请求分类', () async {
    final repository = _PythonRepository();
    final explore = await _open(repository);
    explore.select('7');
    await pumpEventQueue();

    final page = repository.pending['7'] = Completer<CatalogPage>();
    final refresh = explore.refresh();
    await explore.store.setSource('hongguo');
    page.complete(CatalogPage([drama('abandoned', source: _source)]));
    await refresh;
    expect(repository.categoryRequests, 0);
    expect(explore.source?.id, 'hongguo');
  });

  test('迟到的 Python 分类响应不覆盖全部页刷新返回的分类', () async {
    final categories = Completer<List<CatalogCategory>>();
    final repository = _PythonRepository()..pendingCategories = categories;
    final explore = await _open(repository);
    explore.select('7');
    await pumpEventQueue();
    await explore.refresh();
    expect(repository.categoryForces, [true]);

    explore.select('');
    await explore.refresh();
    categories.complete(const [
      CatalogCategory.all,
      CatalogCategory('9', '旧分类'),
    ]);
    await pumpEventQueue();
    expect(repository.categoryForces, [true]);
    expect(explore.tabs.where((tab) => !tab.local).map((tab) => tab.id), [
      '',
      '7',
      '8',
    ]);
  });

  test('新鲜缓存提供分类，切换标签取消旧请求，迟到的列表不覆盖当前内容', () async {
    final request = Completer<CatalogPage>();
    final repository = _PythonRepository()
      ..cachedPages['$_source|'] = _home('cached', fresh: true)
      ..pending['7'] = request;
    final explore = await _open(repository);
    expect(repository.catalogRequests, isEmpty);
    expect(explore.tabs.map((e) => e.id), ['', '7', '8']);
    explore.select('7');
    await pumpEventQueue();
    expect(explore.feed!.loading, isTrue);
    explore.select('8');
    await pumpEventQueue();
    expect(repository.cancelled, [_source]);
    expect(explore.items.single.title, '8-1');
    request.complete(_home('abandoned'));
    await pumpEventQueue();
    expect(explore.feedOf(_movies).items, isEmpty);
    explore.select('7');
    await pumpEventQueue();
    expect(explore.items.single.title, '7-1');
    expect(repository.catalogRequests, ['7/1', '8/1', '7/1']);
    expect(repository.categoryRequests, 0);
  });

  test('慢缓存不阻塞首页网络请求，迟到的缓存不能替换分类', () async {
    final cache = Completer<CatalogPage>();
    final repository = _PythonRepository()..pendingCache = cache;
    final explore = await _open(repository);
    expect(repository.catalogRequests, isEmpty);
    final loaded = Completer<void>();
    explore.addListener(() {
      if (!explore.feed!.loading && !loaded.isCompleted) loaded.complete();
    });
    await loaded.future.timeout(const Duration(seconds: 8));
    cache.complete(_home('late', tab: 'old'));
    await pumpEventQueue();
    expect(explore.items.single.title, 'home');
    expect(explore.tabs.map((e) => e.id), ['', '7', '8']);
    expect(repository.catalogRequests, ['/1']);
  });

  test('过期片单立即显示，失败保留缓存，重试不覆盖新的分类', () async {
    final request = Completer<CatalogPage>();
    final repository = _PythonRepository()
      ..cachedPages['$_source|'] = _home('cached')
      ..pending[''] = request;
    final explore = await _open(repository);
    expect(explore.items.single.title, 'cached');
    expect(explore.feed!.loading, isTrue);
    request.completeError(AppFailure('timeout'));
    await pumpEventQueue();
    expect(explore.items.single.title, 'cached');
    expect(explore.feed!.error, 'timeout');
    expect(explore.feed!.hasMore, isFalse);
    final late = repository.pending[''] = Completer<CatalogPage>();
    final older = explore.refresh();
    await explore.refresh();
    late.complete(_home('older', tab: 'old'));
    await older;
    expect(explore.items.single.title, 'refreshed');
    expect(explore.tabs.map((e) => e.id), ['', '7', '8']);
  });

  test('离开正在刷新的首页后，迟到的分类不能替换已选择的标签', () async {
    final request = Completer<CatalogPage>();
    final repository = _PythonRepository()
      ..cachedPages['$_source|'] = _home('cached')
      ..pending[''] = request;
    final explore = await _open(repository);
    explore.select('7');
    await pumpEventQueue();
    request.complete(_home('abandoned', tab: 'old'));
    await pumpEventQueue();
    expect(explore.tab.id, '7');
    expect(explore.tabs.map((e) => e.id), contains('7'));
    expect(explore.items.single.title, '7-1');
  });

  test('慢请求只恢复已返回的缓存分类，切源后不显示旧结果', () async {
    final request = Completer<CatalogPage>();
    final repository = _PythonRepository()..pending[''] = request;
    final explore = await _open(repository);
    expect(explore.slow, isFalse);
    repository.cachedPages['$_source|'] = CatalogPage(
      const [],
      categories: const [CatalogCategory.all, _movies],
    );
    final waiting = Completer<void>();
    explore.addListener(() {
      if (explore.slow && explore.tabs.length == 2 && !waiting.isCompleted) {
        waiting.complete();
      }
    });
    await waiting.future.timeout(const Duration(seconds: 12));
    expect(explore.feed!.loading, isTrue);
    expect(repository.catalogRequests, ['/1']);
    expect(repository.categoryRequests, 0);
    await explore.store.setSource('hongguo');
    request.complete(_home('abandoned'));
    await pumpEventQueue();
    expect(explore.slow, isFalse);
    expect(explore.source?.id, 'hongguo');
    expect(explore.items.any((item) => item.source == _source), isFalse);
  });

  test('Python 首屏超时在普通模式记录通用诊断，无痕模式不留记录', () async {
    final store = await openStore();
    await DiaryService.clear();
    addTearDown(DiaryService.clear);
    final requests = <Map<String, dynamic>>[];
    final cancelled = <int>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        if (input['action'] == 'cancelRead') {
          cancelled.add(input['sequence'] as int);
          return {'ok': true};
        }
        requests.add(input);
        throw TimeoutException('站源私有信息');
      },
    )..access = store;
    final catalog = SourceCatalog(repository, SourceSite.byId(_source));
    for (final mode in ['off', 'adult', 'all']) {
      await store.setIncognitoBrowse(mode);
      for (final force in [false, true]) {
        final revision = DiaryService.revision.value;
        await expectLater(
          catalog.fetch(CatalogCategory.all, force: force),
          throwsA(
            isA<AppFailure>().having(
              (failure) => failure.message,
              '消息',
              '站源响应超时，请重试',
            ),
          ),
        );
        expect(requests.last['force'], force);
        expect(requests.last['incognito'], mode);
        expect(cancelled.last, requests.last['sequence']);
        expect(DiaryService.revision.value - revision, mode == 'off' ? 1 : 0);
      }
    }
    expect(DiaryService.entries, hasLength(2));
    expect(DiaryService.entries, everyElement(endsWith('[Core] catalog 超时')));
  });

  test('取消 Python 分类请求不取消搜索、其他站源或相邻通道', () async {
    final reply = Completer<Map<String, dynamic>>();
    final cancelled = <int>[];
    final repository = NativeRepository(
      request: (body) async {
        final input = jsonDecode(body) as Map<String, dynamic>;
        if (input['action'] == 'cancelRead') {
          cancelled.add(input['sequence'] as int);
          return {'ok': true};
        }
        return reply.future;
      },
    );
    final requests = [
      repository.catalog(_source, query: 'q'),
      repository.catalog(_source, category: '7'),
      repository.catalog('hongguo'),
      repository.catalog(_source, lane: 'ahead'),
    ];
    await repository.cancelCatalog(source: _source);
    expect(cancelled, [2]);
    reply.complete({
      'ok': true,
      'data': {'items': []},
    });
    await Future.wait(requests);
  });
}
