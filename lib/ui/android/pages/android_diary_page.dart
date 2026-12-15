part of '../../settings/diary_view.dart';

enum _DiaryFilter {
  all,
  failures,
  other;

  String get label => switch (this) {
    all => tr('全部'),
    failures => tr('仅失败'),
    other => tr('其他日志'),
  };
}

class _AndroidDiaryPage extends StatefulWidget {
  const _AndroidDiaryPage();

  @override
  State<_AndroidDiaryPage> createState() => _AndroidDiaryPageState();
}

class _AndroidDiaryPageState extends State<_AndroidDiaryPage> {
  final _query = TextEditingController();
  var _filter = _DiaryFilter.all;
  var _exporting = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _report(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _export(String logs) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await FilePicker.saveFile(
        fileName: '$appSlug-diagnostics-$date.txt',
        mimeType: 'text/plain',
        bytes: Uint8List.fromList(utf8.encode(logs)),
      );
      if (saved != null) _report(tr('诊断日志已导出'));
    } catch (failure) {
      _report(tr('无法导出诊断日志：{0}', [failure]));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _clear() async {
    final confirmed = await showCineConfirm(
      context,
      title: tr('清空日记记录？'),
      message: tr('将清空本机的应用与播放器日志，观看记录不会受影响。'),
      action: tr('清空'),
      danger: true,
    );
    if (confirmed && mounted) await DiaryService.clear();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([DiaryService.revision, _query]),
    builder: (context, _) {
      final query = _query.text.trim().toLowerCase();
      final all = DiaryService.entries;
      final entries = all.reversed
          .where(
            (entry) =>
                (query.isEmpty || entry.toLowerCase().contains(query)) &&
                switch (_filter) {
                  _DiaryFilter.all => true,
                  _DiaryFilter.failures => _failure.hasMatch(entry),
                  _DiaryFilter.other => !_failure.hasMatch(entry),
                },
          )
          .toList(growable: false);
      final filtered = _filter != _DiaryFilter.all || query.isNotEmpty;
      String transcript() =>
          filtered ? entries.reversed.join('\n') : DiaryService.fullText;
      final design = AndroidDesign.of(context);
      final colors = Theme.of(context).colorScheme;
      return CinePageFrame(
        title: tr('播放调试日记'),
        back: true,
        search: _query,
        searchHint: tr('搜索日志'),
        ribbon: CinePillRibbon(
          label: tr('筛选日志'),
          children: [
            for (final filter in _DiaryFilter.values)
              CineFilterPill(
                label: filter.label,
                selected: _filter == filter,
                onPressed: () => setState(() => _filter = filter),
              ),
          ],
        ),
        body: (context, top, bottom, inset) => SelectionArea(
          child: CineCollectionScroll(
            top: top,
            bottom: bottom,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
                sliver: SliverToBoxAdapter(
                  child: SelectionContainer.disabled(
                    child: CineGroupedCard(
                      padding: const EdgeInsets.all(10),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          CineFilterPill(
                            label: filtered ? tr('复制筛选结果') : tr('复制全部'),
                            icon: Icons.copy_rounded,
                            onPressed: entries.isEmpty
                                ? null
                                : () => copyWithFeedback(
                                    context,
                                    transcript(),
                                    tr('日记已复制'),
                                  ),
                          ),
                          CineActionPill(
                            label: _exporting
                                ? tr('正在处理')
                                : filtered
                                ? tr('导出筛选结果')
                                : tr('导出日志'),
                            icon: Icons.file_download_outlined,
                            onPressed: entries.isEmpty || _exporting
                                ? null
                                : () => _export(transcript()),
                          ),
                          CineFilterPill(
                            label: tr('清空'),
                            icon: Icons.delete_outline_rounded,
                            onPressed: all.isEmpty ? null : _clear,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (entries.isEmpty)
                SliverToBoxAdapter(
                  child: CineEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: all.isEmpty ? tr('暂无日记记录') : tr('没有匹配的日志'),
                    description: all.isEmpty
                        ? tr('应用与播放器事件会显示在这里。')
                        : tr('试试其他筛选项或关键词。'),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: SliverList.separated(
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 4),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final failed = _failure.hasMatch(entry);
                      return CineGroupedCard(
                        borderRadius: BorderRadius.circular(
                          CineRadius.radiusSM,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: Text(
                          entry,
                          style: design.meta.copyWith(
                            fontFamily: 'monospace',
                            color: failed ? colors.error : design.textPrimary,
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
