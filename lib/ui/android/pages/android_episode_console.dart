import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../drama_details.dart';
import '../../../models.dart';
import '../../theme/android_design.dart';
import '../../theme/motion.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_poster_card.dart';
import '../components/cine_pressable.dart';

class AndroidEpisodeConsole extends StatefulWidget {
  const AndroidEpisodeConsole({
    super.key,
    required this.details,
    required this.group,
    required this.onPlay,
  });

  final DramaDetails details;
  final int group;
  final ValueChanged<int> onPlay;

  @override
  State<AndroidEpisodeConsole> createState() => _AndroidEpisodeConsoleState();
}

class _AndroidEpisodeConsoleState extends State<AndroidEpisodeConsole> {
  final _current = GlobalKey();
  final _selectedGroup = GlobalKey();
  late final _pages = PageController(
    initialPage: widget.group,
    keepPage: false,
  );
  bool _reversed = false;
  bool _jumping = false;
  bool _swiping = false;
  static const _gap = 8.0;

  DramaDetails get _details => widget.details;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant AndroidEpisodeConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.group != oldWidget.group) _sync();
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _sync() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_details.allowed) return;
    if (!_swiping) _jumpToGroup(_details.group);
    _revealGroup();
  });

  void _jumpToGroup(int group) {
    if (!_pages.hasClients || group < 0 || group >= _details.groupCount) return;
    final page = _details.pageOf(group, reversed: _reversed);
    if (((_pages.page ?? page) - page).abs() < .01) return;
    _jumping = true;
    try {
      _pages.jumpToPage(page);
    } finally {
      _jumping = false;
    }
  }

  void _selectGroup(int group) {
    if (!_details.allowed) return;
    _swiping = false;
    _details.selectGroup(group);
    _jumpToGroup(group);
    _sync();
  }

  void _revealGroup() {
    final target = _selectedGroup.currentContext;
    if (target == null) return;
    final box = target.findRenderObject();
    final position = Scrollable.maybeOf(
      target,
      axis: Axis.horizontal,
    )?.position;
    if (box == null || position == null) return;
    position.ensureVisible(
      box,
      alignment: .42,
      duration: Motion.of(target, Motion.short),
      curve: Motion.standard,
    );
  }

  Future<void> _pickGroup() async {
    final dramaId = _details.drama.id;
    final group = await showCineChoices(
      context,
      title: tr('选集分段'),
      choices: [
        for (var page = 0; page < _details.groupCount; page++)
          CineChoice(
            _details.groupAt(page, reversed: _reversed),
            _details.groupLabel(_details.groupAt(page, reversed: _reversed)),
          ),
      ],
      selected: widget.group,
    );
    if (mounted &&
        group != null &&
        _details.drama.id == dramaId &&
        group < _details.groupCount) {
      _selectGroup(group);
    }
  }

  void _toggleOrder() {
    setState(() => _reversed = !_reversed);
    _selectGroup(_details.groupAt(0, reversed: _reversed));
  }

  void _locateCurrent(int index) {
    _selectGroup(index ~/ episodeGroupSize);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _current.currentContext;
      if (target == null) return;
      final box = target.findRenderObject();
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      if (box == null || position == null) return;
      position.ensureVisible(
        box,
        alignment: .26,
        duration: Motion.of(target, Motion.medium),
        curve: Motion.standard,
      );
    });
  }

  bool _pageScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal ||
        _jumping) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _swiping = true;
    } else if (notification is ScrollEndNotification && _swiping) {
      _swiping = false;
      final page = _pages.page?.round();
      if (page != null && page >= 0 && page < _details.groupCount) {
        final group = _details.groupAt(page, reversed: _reversed);
        _details.selectGroup(group);
        _sync();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => CineGroupedCard(
    padding: const EdgeInsets.all(CineSpace.spaceXS),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CineSpace.spaceXS,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
          child: CineSectionHeader(
            title: tr('选集'),
            count: _details.episodes.length,
          ),
        ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            if (_details.currentIndex case final index?)
              CineFilterPill(
                label: tr('定位当前'),
                icon: Icons.my_location_rounded,
                onPressed: () => _locateCurrent(index),
              ),
            if (_details.episodes.length > 1)
              CineFilterPill(
                label: _reversed ? tr('倒序') : tr('正序'),
                icon: Icons.swap_vert_rounded,
                selected: _reversed,
                onPressed: _toggleOrder,
              ),
          ],
        ),
        if (_details.groupCount > 1) _groupBar(),
        _grid(context),
      ],
    ),
  );

  Widget _groupBar() => Row(
    children: [
      Expanded(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: Row(
            spacing: 6,
            children: [
              for (var page = 0; page < _details.groupCount; page++)
                _chip(_details.groupAt(page, reversed: _reversed)),
            ],
          ),
        ),
      ),
      CineRoundAction(
        icon: Icons.apps_rounded,
        label: tr('选集分段'),
        onPressed: _pickGroup,
      ),
    ],
  );

  Widget _chip(int group) => CineFilterPill(
    key: group == widget.group ? _selectedGroup : ValueKey(group),
    label: _details.groupLabel(group),
    selected: group == widget.group,
    onPressed: () => _selectGroup(group),
  );

  Widget _grid(BuildContext context) {
    final named = _details.episodes.any(
      (episode) => episode.named || episode.audio,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final cellHeight = named
        ? math.max(56.0, scaler.scale(14) * 2.64 + 14)
        : math.max(
            54.0,
            scaler.scale(15) * 1.3 +
                math.max(15, scaler.scale(10.5) * 1.2) +
                10,
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final pad = isAndroidPadUi(context);
        final minWidth = math.max(48.0, scaler.scale(15) * 2.6);
        final availableCols = ((width + _gap) / (minWidth + _gap))
            .floor()
            .clamp(1, 8);
        final columns = named
            ? 1
            : math.min(
                availableCols,
                pad ? (width / 90).floor().clamp(6, 8) : 5,
              );
        if (_details.groupCount <= 1) {
          return _rows(0, columns, cellHeight, named);
        }
        final itemCount = _details.episodeIndicesIn(widget.group).length;
        final rows = (itemCount / columns).ceil();
        final height = rows * cellHeight + math.max(0, rows - 1) * _gap;
        return AnimatedSize(
          alignment: Alignment.topCenter,
          duration: Motion.of(context, Motion.short),
          curve: Motion.standard,
          child: SizedBox(
            height: height,
            child: NotificationListener<ScrollNotification>(
              onNotification: _pageScroll,
              child: PageView.builder(
                controller: _pages,
                itemCount: _details.groupCount,
                onPageChanged: (page) {
                  if (!_swiping && !_jumping) {
                    _details.selectGroup(
                      _details.groupAt(page, reversed: _reversed),
                    );
                  }
                },
                itemBuilder: (context, page) => ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: _rows(
                      _details.groupAt(page, reversed: _reversed),
                      columns,
                      cellHeight,
                      named,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _rows(int group, int columns, double cellHeight, bool named) {
    final indices = _details.episodeIndicesIn(group, reversed: _reversed);
    final current = _details.currentIndex;
    final resume = _details.watch == null ? null : _details.resumeIndex;
    Widget cell(int index) => _EpisodeTile(
      key: index == current ? _current : ValueKey(index),
      episode: _details.episodes[index],
      named: named,
      current: index == current,
      resume: index == resume,
      watched:
          current != null &&
          (index < current ||
              (index == current && _details.watch?.finished == true)),
      onPlay: () => widget.onPlay(index),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: _gap,
      children: [
        for (var row = 0; row < indices.length; row += columns)
          SizedBox(
            height: cellHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _gap,
              children: [
                for (var i = 0; i < columns; i++)
                  Expanded(
                    child: row + i < indices.length
                        ? cell(indices[row + i])
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    super.key,
    required this.episode,
    required this.named,
    required this.current,
    required this.resume,
    required this.watched,
    required this.onPlay,
  });

  final Episode episode;
  final bool named;
  final bool current;
  final bool resume;
  final bool watched;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = current || resume;
    final fill = active
        ? colors.primaryContainer
        : watched
        ? design.surfaceCard
        : design.surfaceElevated;
    final ink = active
        ? colors.onPrimaryContainer
        : watched
        ? design.textSecondary
        : design.textPrimary;
    final icon = active
        ? Icons.play_arrow_rounded
        : watched
        ? Icons.check_rounded
        : episode.audio
        ? Icons.headphones_rounded
        : null;
    final label = [
      episode.label,
      if (current)
        tr('当前第 {0} 集', [episode.number])
      else if (resume)
        tr('继续播放'),
      if (watched) tr('已看过'),
      if (episode.vip) tr('VIP 内容'),
    ].join(' · ');
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusSM));
    final vip = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Color.lerp(design.vipGold, Colors.white, .4)!,
            design.vipGold,
          ],
        ),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        child: Text(
          'VIP',
          style: design.micro.copyWith(
            fontSize: 9,
            color: const Color(0xFF21140A),
          ),
          maxLines: 1,
        ),
      ),
    );
    return CinePressable(
      expand: true,
      onTap: onPlay,
      haptic: CineHaptic.selection,
      semanticLabel: label,
      selected: active,
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: fill,
          borderRadius: radius,
          border: Border.all(
            color: active
                ? colors.primary
                : episode.vip
                ? design.vipGold.withValues(alpha: .72)
                : design.hairline,
          ),
        ),
        child: named
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(
                      icon ?? Icons.play_circle_outline_rounded,
                      size: 19,
                      color: ink,
                    ),
                    Expanded(
                      child: Text(
                        episode.label,
                        style: tabular(design.cardTitle).copyWith(color: ink),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (episode.vip) vip,
                  ],
                ),
              )
            : Padding(
                padding: const EdgeInsets.fromLTRB(4, 3, 4, 5),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (icon != null)
                      PositionedDirectional(
                        top: 0,
                        start: 0,
                        child: Icon(icon, size: 14, color: ink),
                      ),
                    if (episode.vip)
                      PositionedDirectional(
                        top: 0,
                        end: 0,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 26),
                          child: FittedBox(fit: BoxFit.scaleDown, child: vip),
                        ),
                      ),
                    Align(
                      alignment: icon == null && !episode.vip
                          ? Alignment.center
                          : Alignment.bottomCenter,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${episode.number}',
                          style: tabular(design.cardTitle).copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: ink,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class AndroidEpisodePlaceholder extends StatelessWidget {
  const AndroidEpisodePlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    return CineGroupedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          CineSectionHeader(title: tr('选集')),
          CineShimmer(
            semanticLabel: tr('正在加载'),
            child: Column(
              spacing: 8,
              children: [
                for (var row = 0; row < 2; row++)
                  Row(
                    spacing: 8,
                    children: [
                      for (var cell = 0; cell < 5; cell++)
                        Expanded(
                          child: Container(
                            height: 52,
                            decoration: BoxDecoration(
                              color: design.shimmerBase,
                              borderRadius: BorderRadius.circular(
                                CineRadius.radiusSM,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
