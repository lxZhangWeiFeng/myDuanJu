import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../diary_service.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../theme/app_design.dart';
import '../widgets/copy_feedback.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

final _failure = RegExp(
  r'\berr\b|error|fail|exception|timed?\s*out|异常|失败|超时|无法解析|错误|HTTP(?:/\d(?:\.\d)?)?\s*[:：]?\s*[45]\d{2}(?!\d)',
  caseSensitive: false,
);

class DiaryView extends StatefulWidget {
  const DiaryView({super.key});

  @override
  State<DiaryView> createState() => _DiaryViewState();
}

class _DiaryViewState extends State<DiaryView> {
  final _scroll = ScrollController();
  var _focused = false;
  var _clearing = false;

  @override
  void initState() {
    super.initState();
    DiaryService.refreshNativeLogs().whenComplete(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    if (step < 0 && position.pixels <= 0) return KeyEventResult.ignored;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  Future<void> _clear() async {
    if (_clearing) return;
    setState(() => _clearing = true);
    try {
      final confirmed = await showCineConfirm(
        context,
        title: tr('清空日记记录？'),
        message: tr('将清空本机的应用与播放器日志，观看记录不会受影响。'),
        action: tr('清空'),
        danger: true,
      );
      if (confirmed && mounted) await DiaryService.clear();
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: DiaryService.fullText));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('日记已复制'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (useCineUi(context)) {
      return _CineDiaryPage(onClear: _clearing ? null : _clear);
    }
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Row(
            spacing: 8,
            children: [
              FocusRing(
                radius: 999,
                child: TextButton.icon(
                  onPressed: _copy,
                  icon: const Icon(Icons.copy_rounded),
                  label: Text(tr('复制全部')),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton.icon(
                  onPressed: _clearing ? null : _clear,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text(tr('清空')),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder(
            valueListenable: DiaryService.revision,
            builder: (context, _, _) {
              final entries = DiaryService.entries.reversed.toList();
              if (entries.isEmpty) {
                return StatusView(
                  title: tr('暂无日记记录'),
                  icon: Icons.receipt_long_outlined,
                );
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Focus(
                  onFocusChange: (focused) =>
                      setState(() => _focused = focused),
                  onKeyEvent: (_, event) => _onKey(event),
                  child: Material(
                    color: colors.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        CineRadius.radiusPanel,
                      ),
                      side: focusVisible(_focused)
                          ? BorderSide(color: colors.onSurface, width: 2)
                          : BorderSide.none,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SelectionArea(
                      child: ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.all(12),
                        itemCount: entries.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            entries[index],
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              color: _failure.hasMatch(entries[index])
                                  ? colors.error
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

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

class _CineDiaryPage extends StatefulWidget {
  const _CineDiaryPage({required this.onClear});
  final VoidCallback? onClear;

  @override
  State<_CineDiaryPage> createState() => _CineDiaryPageState();
}

class _CineDiaryPageState extends State<_CineDiaryPage> {
  final _query = TextEditingController();
  var _filter = _DiaryFilter.all;
  var _exporting = false;
  var _keyword = '';
  (int, String, _DiaryFilter)? _cacheKey;
  late List<String> _filtered;
  late bool _empty;

  @override
  void initState() {
    super.initState();
    _query.addListener(() {
      final keyword = _query.text.trim().toLowerCase();
      if (_keyword != keyword) setState(() => _keyword = keyword);
    });
  }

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
      if (failure is PlatformException &&
          failure.code == 'explorer_not_found') {
        _report(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
      } else {
        _report(tr('无法导出诊断日志：{0}', [failure]));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<String> _entries() {
    final key = (DiaryService.revision.value, _keyword, _filter);
    if (_cacheKey != key) {
      final all = DiaryService.entries;
      _empty = all.isEmpty;
      _filtered = all.reversed
          .where(
            (entry) =>
                (_keyword.isEmpty || entry.toLowerCase().contains(_keyword)) &&
                switch (_filter) {
                  _DiaryFilter.all => true,
                  _DiaryFilter.failures => _failure.hasMatch(entry),
                  _DiaryFilter.other => !_failure.hasMatch(entry),
                },
          )
          .toList(growable: false);
      _cacheKey = key;
    }
    return _filtered;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: DiaryService.revision,
    builder: (context, _) {
      final filtered = _filter != _DiaryFilter.all || _keyword.isNotEmpty;
      final entries = _entries();
      String transcript() =>
          filtered ? entries.reversed.join('\n') : DiaryService.fullText;
      final design = AppDesign.of(context);
      final colors = Theme.of(context).colorScheme;
      return CinePageFrame(
        title: tr('播放调试日记'),
        maxContentWidth: AppLayoutWidth.settings,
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
                            onPressed: _empty ? null : widget.onClear,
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
                    title: _empty ? tr('暂无日记记录') : tr('没有匹配的日志'),
                    description: _empty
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
