import 'dart:async';

import 'package:flutter/material.dart';

import '../../aggregate_search.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../cross_source_search.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../source_catalog.dart';
import '../app_scope.dart';
import '../components/cine_cards.dart';
import '../theme/app_design.dart';
import '../widgets/source_health_badge.dart';
import 'player_chrome.dart';

class SourceSwitchDrawer extends StatefulWidget {
  const SourceSwitchDrawer({
    super.key,
    required this.store,
    required this.drama,
    this.session,
    this.onStart,
    this.onDrama,
  });

  final LocalStore store;
  final Drama drama;
  final PlaybackSession? session;
  final VoidCallback? onStart;
  final ValueChanged<Drama>? onDrama;

  @override
  State<SourceSwitchDrawer> createState() => _SourceSwitchDrawerState();
}

class _SourceSwitchDrawerState extends State<SourceSwitchDrawer>
    with SingleTickerProviderStateMixin {
  static int _nextScope = 0;
  final _scope = 'switch-source-${++_nextScope}';
  final _matches = <String, List<Drama>>{};
  late final _epoch = widget.store.profileEpoch;
  late final _tabs = TabController(
    length: 2,
    vsync: this,
    initialIndex:
        widget.session == null || (widget.session?.routeCount ?? 0) <= 1
        ? 1
        : 0,
  );
  AppRepository? _repository;
  late final _search = AggregateSearch(
    load: (site, query, timeout) => SourceCatalog(
      _repository!,
      site,
    ).search(query, scope: _scope, timeout: timeout),
  );
  List<SourceSite> _targets = const [];
  bool _started = false;
  bool _searching = false;
  bool _switching = false;
  int _request = 0;
  int _failed = 0;
  int _next = 0;
  String? _failure;

  bool get _authorized =>
      widget.store.profileEpoch == _epoch && widget.store.canBrowse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_repository != null) return;
    _repository = AppScope.of(context).repository;
    _tabs.addListener(_tabChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tabChanged();
    });
  }

  void _tabChanged() {
    if (_tabs.index == 1 && !_started && _authorized) {
      _started = true;
      _targets = crossSourceTargets(
        widget.store.sources,
        origin: widget.drama.source,
        pinned: widget.store.pinnedSources,
        health: _repository!.sourceHealth,
      );
      unawaited(_searchBatch());
    }
  }

  Future<void> _searchBatch({bool all = false}) async {
    if (_searching || !_authorized) return;
    final query = dramaSearchTitle(widget.drama.title);
    final batch = _targets
        .skip(_next)
        .where((site) => widget.store.allowsSource(site.id));
    final sources = (all ? batch : batch.take(automaticCrossSourceLimit))
        .toList();
    _next = all
        ? _targets.length
        : sources.isEmpty
        ? _targets.length
        : _targets.indexOf(sources.last) + 1;
    if (query.isEmpty || sources.isEmpty) {
      setState(() {});
      return;
    }
    setState(() => _searching = true);
    await _search.start(
      query,
      sources,
      onProgress: (progress) {
        if (!mounted || !_authorized) return;
        setState(() {
          if (progress.complete) _failed += progress.failedSources;
          _matches.addAll(progress.matches);
        });
      },
    );
    if (mounted) setState(() => _searching = false);
  }

  Future<void> _chooseRoute(int index) async {
    final session = widget.session;
    if (session == null) return;
    await _choose(() async => await session.switchRoute(index) ? '' : null);
  }

  Future<void> _chooseDrama(Drama drama) async {
    if (!_authorized || !widget.store.allowsSource(drama.source)) return;
    final session = widget.session;
    if (session == null) {
      if (_close()) widget.onDrama?.call(drama);
      return;
    }
    await _choose(() async {
      final result = await session.switchSourceDrama(drama);
      if (result == null) return null;
      return result.playedEpisode == result.requestedEpisode
          ? ''
          : tr('目标站源没有第 {0} 集，已切到第 {1} 集', [
              result.requestedEpisode,
              result.playedEpisode,
            ]);
    });
  }

  bool _close() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    _request++;
    route.navigator!.pop();
    return true;
  }

  Future<void> _choose(Future<String?> Function() action) async {
    final route = ModalRoute.of(context);
    if (_switching || route == null || !route.isCurrent) return;
    final request = ++_request;
    setState(() {
      _switching = true;
      _failure = null;
    });
    try {
      final notice = await action();
      if (!mounted || request != _request || !route.isCurrent || !_authorized) {
        return;
      }
      if (notice == null) {
        setState(() => _failure = tr('切换未能完成，请重试'));
        return;
      }
      if (notice.isNotEmpty) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(notice)));
      }
      _close();
    } catch (error) {
      if (mounted && request == _request && route.isCurrent) {
        setState(
          () =>
              _failure = error is AppFailure ? error.message : tr('切换未能完成，请重试'),
        );
      }
    } finally {
      if (mounted && request == _request) setState(() => _switching = false);
    }
  }

  @override
  void dispose() {
    _request++;
    _tabs.dispose();
    _search.cancel();
    unawaited(
      _repository?.cancelSearch(scope: _scope).catchError((Object _) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      ?widget.session,
      widget.store.sourceListenable,
      widget.store.sessionListenable,
    ]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (AppScope.formFactorOf(context) == FormFactor.television) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CineSpace.spaceMD),
            child: Text(tr('线路与换源'), style: AppDesign.of(context).pageTitle),
          ),
          TabBar(
            controller: _tabs,
            tabs: [
              Tab(text: tr('本源线路')),
              Tab(text: tr('跨源换源')),
            ],
          ),
        ] else ...[
          if (Theme.of(context).brightness == Brightness.light)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('线路与换源'),
                      style: AppDesign.of(context).sectionTitle,
                    ),
                  ),
                  IconButton(
                    onPressed: _close,
                    tooltip: tr('关闭'),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            )
          else
            PlayerHeader(title: tr('线路与换源'), onClose: _close),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ListenableBuilder(
              listenable: _tabs,
              builder: (context, _) => CineSegmentedControl<int>(
                segments: [
                  CineSegment(value: 0, label: tr('本源线路')),
                  CineSegment(value: 1, label: tr('跨源换源')),
                ],
                value: _tabs.index,
                onChanged: _tabs.animateTo,
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_switching) const LinearProgressIndicator(),
        if (_failure case final error?)
          Padding(
            padding: const EdgeInsets.all(CineSpace.spaceXS),
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [_routes(), _sources()],
          ),
        ),
      ],
    ),
  );

  Widget _row(ListTile tile) {
    if (AppScope.formFactorOf(context) == FormFactor.television) return tile;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Theme.of(context).brightness == Brightness.light
          ? CineGroupedCard(padding: EdgeInsets.zero, child: tile)
          : PlayerGlass(child: tile),
    );
  }

  Widget _routes() {
    final session = widget.session;
    return ListView(
      children: [
        if (session == null)
          _row(
            ListTile(
              title: Text(tr('开始播放后可选择本源线路')),
              leading: const Icon(Icons.play_arrow_rounded),
              onTap: widget.onStart == null
                  ? null
                  : () {
                      if (_close()) widget.onStart?.call();
                    },
            ),
          )
        else if (session.routeCount == 0)
          ListTile(title: Text(tr('暂无可切换的播放线路')))
        else
          for (var i = 0; i < session.routeCount; i++)
            _row(
              ListTile(
                title: Text(tr('线路 {0}', [i + 1])),
                leading: Icon(
                  i == session.routeIndex
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                selected: i == session.routeIndex,
                enabled: !_switching && !session.loading,
                onTap: () => _chooseRoute(i),
              ),
            ),
      ],
    );
  }

  Widget _sources() {
    final results = !_authorized
        ? const <Drama>[]
        : crossSourceMatches(widget.drama.title, [
            for (final site in _targets)
              if (widget.store.allowsSource(site.id)) ...?_matches[site.id],
          ]);
    return ListView(
      children: [
        for (final drama in results)
          _row(
            ListTile(
              title: Text(SourceSite.byId(drama.source).name),
              subtitle: Text(
                '${tr('共 {0} 集', [drama.episodes])} · ${drama.releaseLabel}',
              ),
              trailing: SourceHealthBadge(
                id: drama.source,
                compact: true,
                showUnknown: true,
              ),
              enabled: !_switching,
              onTap: () => _chooseDrama(drama),
            ),
          ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.all(CineSpace.spaceSM),
            child: LinearProgressIndicator(),
          )
        else if (results.isEmpty)
          ListTile(title: Text(tr('没有找到其他站源的同名剧'))),
        if (_failed > 0 && _authorized)
          ListTile(subtitle: Text(tr('{0} 个站源未能完成搜索', [_failed]))),
        if (_authorized && !_searching && _next < _targets.length)
          _row(
            ListTile(
              leading: const Icon(Icons.search_rounded),
              title: Text(tr('搜索更多站源')),
              onTap: () => _searchBatch(all: true),
            ),
          ),
      ],
    );
  }
}
