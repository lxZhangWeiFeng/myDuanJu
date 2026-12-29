part of 'detail_page.dart';

extension _DetailEpisodesSection on _DetailPageState {
  Widget _episodeStatus(DramaDetails details, {bool autofocus = false}) =>
      FadeSwitcher(
        child: details.loading
            ? AppScope.formFactorOf(context) == FormFactor.phone
                  ? const DetailEpisodeGridSkeleton(key: ValueKey('loading'))
                  : StatusView.loading(key: const ValueKey('loading'))
            : _episodeError(details, autofocus),
      );

  Widget _episodeError(DramaDetails details, bool autofocus) {
    final unavailable = details.errorCode == 'source_unavailable';
    return StatusView(
      key: const ValueKey('error'),
      title: unavailable
          ? tr('剧集已下架或不存在')
          : details.error != null
          ? tr('剧集信息暂时不可用')
          : tr('暂时没有可播放的集数'),
      message: unavailable
          ? tr('该剧集可能已被下架或删除。')
          : details.error ?? tr('可以更新剧集信息后重试。'),
      icon: Icons.error_outline_rounded,
      action: unavailable ? null : tr('重试'),
      onAction: unavailable ? null : () => details.load(force: true),
      autofocus: autofocus,
    );
  }

  Widget _episodeTitle(DramaDetails details, DetailMetrics m) {
    final current = details.currentIndex;
    final summary = [
      tr('{0} 集', [details.episodes.length]),
      if (current != null) tr('当前第 {0} 集', [details.episodes[current].number]),
    ].join(' · ');
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          tr('选集'),
          style: TextStyle(fontSize: m.section, fontWeight: FontWeight.w700),
        ),
        Text(
          summary,
          style: TextStyle(
            fontSize: m.summary,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _seasonRow(DramaDetails details, DetailMetrics m) => SeasonStrip(
    seasons: details.seasons,
    current: details.drama.id,
    store: widget.store,
    metaSize: m.meta,
    tagSize: m.tag,
    sectionSize: m.section,
    currentStatus: tr('正在浏览'),
    collapsed: AppScope.formFactorOf(context) == FormFactor.window,
    onSelected: (season) => unawaited(_selectSeason(season)),
  );

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (season.drama.id == details.drama.id) return;
    _cancelPreopen();
    _handle?.dispose();
    _handle = null;
    _preopenedDrama = null;
    await details.selectSeason(season);
  }

  List<Widget> _groupChips(
    DramaDetails details,
    DetailMetrics m, {
    required bool reversed,
  }) => [
    for (var page = 0; page < details.groupCount; page++)
      _groupChip(details, m, details.groupAt(page, reversed: reversed)),
  ];

  Widget _wideGroupBar(
    DramaDetails details,
    DetailMetrics m, {
    required bool reversed,
  }) {
    if (details.groupCount <= 8) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _groupChips(details, m, reversed: reversed),
      );
    }
    return Row(
      spacing: 8,
      children: [
        Expanded(child: _groupStrip(details, m, reversed: reversed)),
        Builder(
          builder: (anchor) => FocusRing(
            radius: m.chipRadius,
            child: OutlinedButton.icon(
              onPressed: () => unawaited(
                _openGroupPicker(anchor, details, reversed: reversed),
              ),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(m.chipRadius),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: Size(0, m.chip),
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              icon: const Icon(Icons.apps_rounded, size: CineIconSize.sm),
              label: Text(tr('全部')),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openGroupPicker(
    BuildContext anchor,
    DramaDetails details, {
    required bool reversed,
  }) async {
    final dramaId = details.drama.id;
    final groups = List.generate(
      details.groupCount,
      (page) => details.groupAt(page, reversed: reversed),
    );
    final picked = await showChoicePanel<int>(
      context: anchor,
      title: tr('选集分段'),
      selected: details.group,
      grid: ChoiceGrid.categories,
      options: [
        for (final group in groups)
          ChoiceOption(group, details.groupLabel(group)),
      ],
    );
    if (!mounted || picked == null || details.drama.id != dramaId) return;
    _swipeTo(details, picked);
  }

  Widget _groupStrip(
    DramaDetails details,
    DetailMetrics m, {
    required bool reversed,
    EdgeInsetsGeometry padding = EdgeInsets.zero,
  }) => EpisodeGroupStrip(
    details: details,
    reversed: reversed,
    labelStyle: (Theme.of(context).textTheme.labelLarge ?? const TextStyle())
        .copyWith(fontSize: m.chipText, fontWeight: FontWeight.w600),
    minimumHeight: m.chip,
    chipPadding: m.chipPadding + 2,
    spacing: 8,
    padding: padding,
    chipBuilder: (group) => _groupChip(details, m, group),
  );

  Widget _groupChip(DramaDetails details, DetailMetrics m, int group) =>
      DetailGroupChip(
        label: details.groupLabel(group),
        selected: group == details.group,
        metrics: m,
        onPressed: () {
          if (group != details.group) {
            unawaited(HapticFeedback.selectionClick());
          }
          _swipeTo(details, group);
        },
      );

  PageController _groupPagerFor(DramaDetails details, bool reversed) {
    final key = (details.drama.id, reversed);
    final pager = _groupPager;
    if (pager != null && key == _groupPagerKey) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _groupPagerKey = key;
    _groupTarget = null;
    _groupDragging = false;
    return _groupPager = PageController(
      initialPage: details.pageOf(details.group, reversed: reversed),
      keepPage: false,
    );
  }

  Widget _swipeGroups(
    DramaDetails details,
    DetailMetrics m, {
    double gutter = 0,
    required bool reversed,
  }) {
    final pager = _groupPagerFor(details, reversed);
    final targetPage = details.pageOf(details.group, reversed: reversed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_groupPager, pager)) _followGroup(targetPage);
    });
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        double heightOf(int page) {
          final resolvedGroup = details.groupAt(page, reversed: reversed);
          final rows = (details.episodesIn(resolvedGroup).length / columns)
              .ceil();
          return rows * extent + math.max(0, rows - 1) * m.cellGap;
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) =>
              _groupScrolled(notification, details, reversed: reversed),
          child: AnimatedBuilder(
            animation: pager,
            builder: (context, child) {
              final page = _pagerReady(pager)
                  ? pager.page ?? targetPage.toDouble()
                  : targetPage.toDouble();
              final last = details.groupCount - 1;
              final low = page.floor().clamp(0, last);
              final high = (low + 1).clamp(0, last);
              return SizedBox(
                height: lerpDouble(heightOf(low), heightOf(high), page - low),
                child: child,
              );
            },
            child: PageView.builder(
              key: ValueKey((details.drama.id, reversed)),
              controller: pager,
              itemCount: details.groupCount,
              itemBuilder: (context, page) {
                final resolvedGroup = details.groupAt(page, reversed: reversed);
                return OverflowBox(
                  alignment: Alignment.topCenter,
                  maxHeight: double.infinity,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: _groupRows(
                      details,
                      m,
                      resolvedGroup,
                      columns,
                      extent,
                      reversed: reversed,
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  bool _groupScrolled(
    ScrollNotification notification,
    DramaDetails details, {
    required bool reversed,
  }) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _groupDragging = true;
      _groupTarget = null;
    } else if (notification is ScrollEndNotification && _groupDragging) {
      _groupDragging = false;
      final pager = _groupPager;
      final page = _pagerReady(pager) ? pager!.page?.round() : null;
      if (page != null) {
        final group = details.groupAt(page, reversed: reversed);
        if (group >= 0 &&
            group < details.groupCount &&
            group != details.group) {
          _swipeTo(details, group);
        }
      }
    }
    return false;
  }

  void _followGroup(int group) {
    final pager = _groupPager;
    if (!mounted || !_pagerReady(pager) || _groupDragging) {
      return;
    }
    final page = pager!.page;
    if (page == null || _groupTarget == group) return;
    if ((page - group).abs() < .01) return;
    final duration = Motion.of(context, Motion.long);
    if (duration == Duration.zero) {
      pager.jumpToPage(group);
      return;
    }
    final from = page.round();
    if ((group - from).abs() > 1) {
      pager.jumpToPage(group > from ? group - 1 : group + 1);
    }
    _groupTarget = group;
    unawaited(
      pager
          .animateToPage(group, duration: duration, curve: Motion.standard)
          .whenComplete(() {
            if (identical(_groupPager, pager) && _groupTarget == group) {
              _groupTarget = null;
            }
          }),
    );
  }

  bool _pagerReady(PageController? pager) =>
      pager != null &&
      pager.positions.length == 1 &&
      pager.position.hasContentDimensions;

  void _renewKeys(String drama) {
    if (drama == _keyedDrama) return;
    _keyedDrama = drama;
    _currentEpisode = GlobalKey();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _keyedDrama == drama) _phoneBarTitle.value = false;
    });
  }

  void _swipeTo(DramaDetails details, int group) => details.selectGroup(group);

  int _columnsFor(DramaDetails details, DetailMetrics m, double width) {
    if (!details.namedEpisodes) {
      if (m.columns == 0) return m.columnsFor(width);
      return ((width + m.cellGap) / (48 + m.cellGap)).floor().clamp(
        1,
        m.columns,
      );
    }
    return math.max(1, ((width + m.cellGap) / (280 + m.cellGap)).floor());
  }

  double _cellExtent(DramaDetails details, DetailMetrics m) {
    final named = details.namedEpisodes;
    final base = named && m.columns == 0 ? 44.0 : m.cell;
    final text = named && m.columns == 0 ? 14.0 : m.cellText;
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(
      base,
      scaler.scale(text) * 1.2 + scaler.scale(11) * 1.2 + 14,
    );
  }

  Widget _grid(
    DramaDetails details,
    DetailMetrics m, {
    required bool reversed,
  }) {
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fade = Motion.of(context, Motion.medium);
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: fade == Duration.zero ? 1 : 0, end: 1),
          duration: fade,
          curve: Motion.standard,
          builder: (context, value, child) =>
              Opacity(opacity: value, child: child),
          child: _groupRows(
            details,
            m,
            details.group,
            _columnsFor(details, m, constraints.maxWidth),
            extent,
            reversed: reversed,
          ),
        );
      },
    );
  }

  Widget _groupRows(
    DramaDetails details,
    DetailMetrics m,
    int group,
    int columns,
    double extent, {
    required bool reversed,
  }) {
    final current = details.currentIndex;
    final indices = details.episodeIndicesIn(group, reversed: reversed);
    final named = details.namedEpisodes;
    Widget cell(int index) {
      final episode = details.episodes[index];
      return DetailEpisodeCell(
        key: index == current
            ? _currentEpisode
            : ValueKey('episode-${episode.number}'),
        episode: episode,
        named: named,
        metrics: m,
        current: index == current,
        watched: current != null && index < current,
        onPressed: () => _play(index),
      );
    }

    return Column(
      spacing: m.cellGap,
      children: [
        for (var row = 0; row < indices.length; row += columns)
          SizedBox(
            height: extent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: m.cellGap,
              children: [
                for (var offset = row; offset < row + columns; offset++)
                  Expanded(
                    child: offset < indices.length
                        ? cell(indices[offset])
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
