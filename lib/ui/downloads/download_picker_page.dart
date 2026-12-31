import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../app_scope.dart';
import '../player/episode_grid.dart';
import '../theme/app_design.dart';
import 'download_actions.dart';

class DownloadPickerPage extends StatefulWidget {
  const DownloadPickerPage({
    super.key,
    required this.store,
    required this.detail,
  });
  final LocalStore store;
  final DramaDetail detail;

  @override
  State<DownloadPickerPage> createState() => _DownloadPickerPageState();
}

class _DownloadPickerPageState extends State<DownloadPickerPage> {
  final _selected = <int>{};
  Set<int> _downloaded = const {};
  Set<int> _downloading = const {};
  bool _marked = false;
  bool _submitting = false;

  List<Episode> get _episodes => widget.detail.episodes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_marked) return;
    _marked = true;
    _loadMarks();
  }

  Future<void> _loadMarks() async {
    try {
      final jobs = await AppScope.of(context).repository.downloads();
      if (!mounted) return;
      final marks = downloadMarks(jobs, widget.detail.drama.id);
      Set<int> indexes(Set<int> numbers) => {
        for (final (index, episode) in _episodes.indexed)
          if (numbers.contains(episode.number)) index,
      };
      setState(() {
        _downloaded = indexes(marks.downloaded);
        _downloading = indexes(marks.downloading);
        _selected.removeWhere(
          (index) =>
              _downloaded.contains(index) || _downloading.contains(index),
        );
      });
    } catch (_) {}
  }

  List<int> get _selectable {
    final includeVip = widget.store.downloadPreferences.includeVip;
    return [
      for (final (index, episode) in _episodes.indexed)
        if (!_downloaded.contains(index) &&
            !_downloading.contains(index) &&
            (includeVip || !episode.vip))
          index,
    ];
  }

  bool get _all {
    final selectable = _selectable;
    return selectable.isNotEmpty && selectable.every(_selected.contains);
  }

  void _toggleAll() => setState(() {
    if (_all) {
      _selected.clear();
    } else {
      _selected.addAll(_selectable);
    }
  });

  Future<void> _submit() async {
    if (_selected.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    final indexes = _selected.toList()..sort();
    final added = await downloadEpisodes(context, widget.store, widget.detail, [
      for (final index in indexes) _episodes[index],
    ]);
    if (!mounted) return;
    if (added) {
      Navigator.pop(context);
    } else {
      setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasVip = _episodes.any((episode) => episode.vip);
    return CinePageFrame(
      title: tr('下载选集'),
      maxContentWidth: AppLayoutWidth.wideContent,
      back: true,
      actions: [
        CineRoundAction(
          icon: _all ? Icons.deselect_rounded : Icons.select_all_rounded,
          label: _all ? tr('取消全选') : tr('全选'),
          selected: _all,
          onPressed: _submitting || _selectable.isEmpty ? null : _toggleAll,
        ),
      ],
      batch: CineBatchBar(
        label: tr('已选择 {0} 集', [_selected.length]),
        actions: [
          CineActionPill(
            label: _submitting ? tr('正在加入下载…') : tr('开始下载'),
            icon: Icons.download_rounded,
            onPressed: _selected.isEmpty || _submitting ? null : _submit,
          ),
        ],
      ),
      body: (context, top, bottom, inset) => EpisodeGrid(
        episodes: _episodes,
        current: -1,
        selecting: !_submitting,
        selected: _selected,
        downloaded: _downloaded,
        downloading: _downloading,
        minCellWidth: isCompactUi(context) ? 60 : 76,
        inset: inset,
        topPadding: top,
        bottomPadding: bottom,
        touch: isTouchPlatform(context),
        cineGlass: true,
        header: Padding(
          padding: EdgeInsets.fromLTRB(inset, top + 8, inset, 0),
          child: CineGroupedCard(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(
                  widget.detail.drama.title,
                  style: AppDesign.of(context).cardTitle,
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    CineBadge(label: tr('已下载'), icon: Icons.check_rounded),
                    CineBadge(label: tr('下载中'), icon: Icons.download_rounded),
                    CineBadge(
                      label: tr('已选'),
                      icon: Icons.check_circle_outline_rounded,
                      tone: CineBadgeTone.accent,
                    ),
                    if (hasVip)
                      const CineBadge(label: 'VIP', tone: CineBadgeTone.vip),
                  ],
                ),
                if (hasVip)
                  Text(tr('VIP 集可能只包含试看内容'), style: AppDesign.of(context).meta),
              ],
            ),
          ),
        ),
        onSelectionChanged: () => setState(() {}),
        onPick: (_) {},
      ),
    );
  }
}
