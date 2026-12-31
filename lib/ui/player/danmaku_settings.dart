import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../danmaku_controller.dart';
import '../../danmaku_filters.dart';
import '../../danmaku_models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../components/cine_pressable.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/slider_tile.dart';
import 'player_chrome.dart';

List<String> get _colorLabels => [
  tr('白色'),
  tr('黄色'),
  tr('青色'),
  tr('粉色'),
  tr('绿色'),
];

class DanmakuSettings extends StatelessWidget {
  const DanmakuSettings({
    super.key,
    this.session,
    this.preferences,
    this.save,
    this.onFailure,
    this.dense = false,
  }) : assert(
         session != null || (preferences != null && save != null),
         '需要 session，或者 preferences 与 save',
       );

  final PlaybackSession? session;
  final PlaybackPreferences? preferences;
  final ValueChanged<PlaybackPreferences>? save;
  final VoidCallback? onFailure;

  final bool dense;

  PlaybackPreferences get _preferences =>
      preferences ?? session?.preferences ?? const PlaybackPreferences();

  Future<void> _apply(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure?.call();
    }
  }

  void _save(PlaybackPreferences next) => save?.call(next);

  double get _scale => _preferences.danmakuScale;
  double get _opacity => _preferences.danmakuOpacity;
  double get _stroke => _preferences.danmakuStroke;
  double get _shadow => _preferences.danmakuShadow;

  Widget _scaleTile() => SliderTile(
    cineSettings: session == null,
    title: tr('字号'),
    subtitle: tr('相对默认字号的比例'),
    value: _scale,
    min: danmakuScaleMin,
    max: danmakuScaleMax,
    divisions: 14,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuScale(value) ?? _asyncSave(scale: value),
    ),
  );

  Widget _opacityTile() => SliderTile(
    cineSettings: session == null,
    title: tr('透明度'),
    subtitle: tr('调低后弹幕更透，不挡画面'),
    value: _opacity,
    min: .1,
    max: 1,
    divisions: 18,
    label: (value) => '${(value * 100).round()}%',
    onChanged: (value) => _apply(
      () => session?.setDanmakuOpacity(value) ?? _asyncSave(opacity: value),
    ),
  );

  Widget _strokeTile() => SliderTile(
    cineSettings: session == null,
    title: tr('描边'),
    subtitle: _stroke == 0 ? tr('关闭') : tr('描边越粗字越突出'),
    value: _stroke,
    min: danmakuStrokeMin,
    max: danmakuStrokeMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuStroke(value) ?? _asyncSave(stroke: value),
    ),
  );

  Widget _shadowTile() => SliderTile(
    cineSettings: session == null,
    title: tr('阴影'),
    subtitle: _shadow == 0 ? tr('关闭') : tr('阴影越浓字越清晰'),
    value: _shadow,
    min: danmakuShadowMin,
    max: danmakuShadowMax,
    divisions: 12,
    label: (value) => value == 0 ? tr('关闭') : value.toStringAsFixed(1),
    onChanged: (value) => _apply(
      () => session?.setDanmakuShadow(value) ?? _asyncSave(shadow: value),
    ),
  );

  Widget _speedTile() => SliderTile(
    cineSettings: session == null,
    title: tr('滚动速度'),
    subtitle: tr('弹幕划过屏幕的快慢'),
    value: _preferences.danmakuSpeed,
    min: danmakuSpeedMin,
    max: danmakuSpeedMax,
    divisions: 15,
    label: (value) => '${value.toStringAsFixed(1)}x',
    onChanged: (value) => _apply(
      () => session?.setDanmakuSpeed(value) ?? _asyncSave(speed: value),
    ),
  );

  Future<void> _asyncSave({
    double? scale,
    int? color,
    double? opacity,
    double? stroke,
    double? shadow,
    bool? bold,
    DanmakuCoverage? coverage,
    double? speed,
    DanmakuMerge? merge,
    List<String>? words,
    int? density,
    bool? sourceColor,
    bool? top,
    bool? bottom,
    bool? smartMerge,
    List<String>? blockedRegexes,
    String? serverUrl,
  }) async {
    _save(
      _preferences.copyWith(
        danmakuScale: scale,
        danmakuColor: color,
        danmakuOpacity: opacity,
        danmakuStroke: stroke,
        danmakuShadow: shadow,
        danmakuBold: bold,
        danmakuCoverage: coverage,
        danmakuSpeed: speed,
        danmakuMerge: merge,
        danmakuWords: words,
        danmakuDensity: density,
        danmakuSourceColor: sourceColor,
        danmakuTopEnabled: top,
        danmakuBottomEnabled: bottom,
        danmakuSmartMerge: smartMerge,
        danmakuBlockedRegexes: blockedRegexes,
        danmakuServerUrl: serverUrl,
      ),
    );
  }

  Future<void> _importLocal() async {
    final current = session;
    if (current == null) return;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xml', 'json'],
    );
    if (file == null) return;
    final imported = await current.importDanmaku(
      file.name,
      file.readAsByteStream(),
    );
    if (!imported) throw FormatException(tr('未找到可用的本地弹幕'));
  }

  Future<void> _editServer(BuildContext context) async {
    final current = _preferences.danmakuServerUrl;
    final controller = TextEditingController(text: current);
    final value = await showPlayerDialog<String>(
      context: context,
      playerStyle: session != null,
      builder: (context) => playerDialog(
        context,
        playerStyle: session != null,
        title: tr('开放弹幕源地址'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(hintText: 'https://example.com'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    await _apply(
      () => session?.setDanmakuServerUrl(value) ?? _asyncSave(serverUrl: value),
    );
  }

  Future<void> _editRegexes(BuildContext context) async {
    final controller = TextEditingController(
      text: _preferences.danmakuBlockedRegexes.join('\n'),
    );
    final value = await showPlayerDialog<String>(
      context: context,
      playerStyle: session != null,
      builder: (context) {
        var invalid = 0;
        return StatefulBuilder(
          builder: (context, setState) => playerDialog(
            context,
            playerStyle: session != null,
            title: tr('正则屏蔽规则'),
            content: TextField(
              controller: controller,
              autofocus: true,
              minLines: 4,
              maxLines: 10,
              onChanged: (value) {
                final next = value
                    .split('\n')
                    .map((line) => line.trim())
                    .where((line) => line.isNotEmpty)
                    .where((line) => compileDanmakuRegex(line) == null)
                    .length;
                setState(() => invalid = next);
              },
              decoration: InputDecoration(
                helperText: invalid == 0
                    ? tr('每行一条，非法规则会自动忽略，最多 30 条')
                    : tr('有 {0} 条规则语法无效，保存时会忽略', [invalid]),
                helperMaxLines: 2,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, controller.text),
                child: Text(tr('保存')),
              ),
            ],
          ),
        );
      },
    );
    controller.dispose();
    if (value == null) return;
    final rules = normalizeDanmakuRegexes(value.split('\n'));
    await _apply(
      () =>
          session?.setDanmakuBlockedRegexes(rules) ??
          _asyncSave(blockedRegexes: rules),
    );
  }

  Future<void> _searchOpen(BuildContext context) async {
    final current = session;
    if (current == null || current.danmaku.serverUrl.isEmpty) return;
    final controller = TextEditingController(text: current.detail.drama.title);
    await showPlayerDialog<void>(
      context: context,
      builder: (context) =>
          _OpenDanmakuSearchDialog(session: current, controller: controller),
    );
    controller.dispose();
  }

  Future<void> _editWords(BuildContext context) async {
    final playerStyle =
        session != null &&
        AppScope.formFactorOf(context) != FormFactor.television;
    final words = await showPlayerDialog<List<String>>(
      context: context,
      playerStyle: session != null,
      builder: (_) => _WordsDialog(
        initial: _preferences.danmakuWords,
        playerStyle: playerStyle,
      ),
    );
    if (words == null) return;
    await _apply(
      () => session?.setDanmakuWords(words) ?? _asyncSave(words: words),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preferences = _preferences;
    final colors = Theme.of(context).colorScheme;
    final label = AppDesign.of(
      context,
    ).meta.copyWith(height: 1.4, color: colors.onSurfaceVariant);
    final cine = AppScope.formFactorOf(context) != FormFactor.television;
    final groups = <(String, List<Widget>)>[
      (
        tr('外观'),
        [
          _scaleTile(),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (index, color) in danmakuColors.indexed)
                  _DanmakuChoice(
                    swatch: Color(color),
                    label: _colorLabels[index],
                    selected: preferences.danmakuColor == color,
                    onSelected: () => _apply(
                      () =>
                          session?.setDanmakuColor(color) ??
                          _asyncSave(color: color),
                    ),
                  ),
              ],
            ),
          ),
          _opacityTile(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('加粗')),
            subtitle: Text(tr('加粗的字在亮背景上更清楚')),
            value: preferences.danmakuBold,
            onChanged: (value) => _apply(
              () => session?.setDanmakuBold(value) ?? _asyncSave(bold: value),
            ),
          ),
          _strokeTile(),
          _shadowTile(),
        ],
      ),
      (
        tr('弹幕扩展'),
        [
          SliderTile(
            cineSettings: session == null,
            title: tr('同屏密度'),
            subtitle: tr('同屏最多显示的弹幕条数'),
            value: preferences.danmakuDensity.toDouble(),
            min: 8,
            max: 60,
            divisions: 52,
            label: (value) => '${value.round()}',
            onChanged: (value) => _apply(
              () =>
                  session?.setDanmakuDensity(value.round()) ??
                  _asyncSave(density: value.round()),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('保留弹幕原色')),
            value: preferences.danmakuSourceColor,
            onChanged: (value) => _apply(
              () =>
                  session?.setDanmakuSourceColor(value) ??
                  _asyncSave(sourceColor: value),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('显示顶部固定弹幕')),
            value: preferences.danmakuTopEnabled,
            onChanged: (value) => _apply(
              () => session?.setDanmakuTop(value) ?? _asyncSave(top: value),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('显示底部固定弹幕')),
            value: preferences.danmakuBottomEnabled,
            onChanged: (value) => _apply(
              () =>
                  session?.setDanmakuBottom(value) ?? _asyncSave(bottom: value),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('智能归一化合并')),
            subtitle: Text(tr('折叠标点、大小写和重复字符后合并相似弹幕')),
            value: preferences.danmakuSmartMerge,
            onChanged: (value) => _apply(
              () =>
                  session?.setDanmakuSmartMerge(value) ??
                  _asyncSave(smartMerge: value),
            ),
          ),
        ],
      ),
      (
        tr('开放弹幕'),
        [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('开放弹幕源地址')),
            subtitle: Text(
              preferences.danmakuServerUrl.isEmpty
                  ? tr('未配置')
                  : preferences.danmakuServerUrl,
            ),
            onTap: () => _editServer(context),
          ),
          if (session != null) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('当前弹幕来源')),
              subtitle: Text(
                session!.danmaku.sourceLabel.isEmpty
                    ? switch (session!.danmaku.origin) {
                        DanmakuOrigin.native => tr('原生弹幕'),
                        DanmakuOrigin.open => tr('开放弹幕'),
                        DanmakuOrigin.local => tr('本地文件'),
                      }
                    : session!.danmaku.sourceLabel,
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('手动搜索改绑')),
              onTap: preferences.danmakuServerUrl.isEmpty
                  ? null
                  : () => _searchOpen(context),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('导入本地 XML / JSON')),
              onTap: () => _apply(_importLocal),
            ),
            _StepOffsetTile(session: session!),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('切回原生弹幕')),
              onTap: session!.danmaku.hasNative
                  ? session!.danmaku.useNative
                  : null,
            ),
          ],
        ],
      ),
      (tr('滚动'), [_speedTile()]),
      (
        tr('合并重复'),
        [
          Text(
            preferences.danmakuMerge == DanmakuMerge.off
                ? tr('关闭时每条弹幕单独滚动。')
                : tr('时间相近、文字完全相同的弹幕并成一条，后面标上出现的次数。'),
            style: label,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final merge in DanmakuMerge.values)
                  _DanmakuChoice(
                    label: merge.label,
                    selected: preferences.danmakuMerge == merge,
                    onSelected: () => _apply(
                      () =>
                          session?.setDanmakuMerge(merge) ??
                          _asyncSave(merge: merge),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      (
        tr('显示区域'),
        [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final coverage in DanmakuCoverage.values)
                  _DanmakuChoice(
                    label: coverage.label,
                    selected: preferences.danmakuCoverage == coverage,
                    onSelected: () => _apply(
                      () =>
                          session?.setDanmakuCoverage(coverage) ??
                          _asyncSave(coverage: coverage),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      (
        tr('屏蔽词'),
        [
          Text(
            preferences.danmakuWords.isEmpty
                ? tr('没有屏蔽词，含屏蔽词的弹幕会直接不显示。')
                : tr('已屏蔽 {0} 个词：{1}', [
                    preferences.danmakuWords.length,
                    preferences.danmakuWords.join(tr('、')),
                  ]),
            style: label,
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('正则屏蔽')),
            subtitle: Text(
              preferences.danmakuBlockedRegexes.isEmpty
                  ? tr('按正则表达式屏蔽弹幕')
                  : tr('已设置 {0} 条正则规则', [
                      preferences.danmakuBlockedRegexes.length,
                    ]),
            ),
            onTap: () => _editRegexes(context),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: cine
                ? session != null
                      ? PlayerAction(
                          icon: Icons.filter_alt_outlined,
                          label: tr('管理屏蔽词'),
                          text: tr('管理屏蔽词'),
                          onPressed: () => _editWords(context),
                        )
                      : CineFilterPill(
                          label: tr('管理屏蔽词'),
                          icon: Icons.filter_alt_outlined,
                          onPressed: () => _editWords(context),
                        )
                : FocusRing(
                    radius: CineRadius.radiusPanel,
                    child: OutlinedButton.icon(
                      onPressed: () => _editWords(context),
                      icon: const Icon(
                        Icons.filter_alt_outlined,
                        size: CineIconSize.md,
                      ),
                      label: Text(tr('管理屏蔽词')),
                    ),
                  ),
          ),
        ],
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (title, items) in groups)
          if (cine)
            _group(context, title, items)
          else ...[
            _section(context, title),
            ...items,
          ],
      ],
    );
  }

  Widget _group(BuildContext context, String title, List<Widget> items) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: AppDesign.of(context).sectionTitle),
        ),
        const SizedBox(height: 8),
        ...items,
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: session == null
          ? CineGroupedCard(child: content)
          : PlayerGlass(padding: const EdgeInsets.all(10), child: content),
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
    padding: EdgeInsets.fromLTRB(0, dense ? 18 : 24, 0, 8),
    child: Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _StepOffsetTile extends StatelessWidget {
  const _StepOffsetTile({required this.session});

  final PlaybackSession session;

  String _label(int value) {
    final seconds = value / 1000;
    return '${seconds >= 0 ? '+' : ''}${seconds.toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final offset = session.danmaku.offsetMs;
    void change(int delta) => session.setDanmakuOffset(offset + delta);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('时间偏移')),
          subtitle: Text('${tr('只影响当前播放会话，正值让弹幕延后出现')} · ${_label(offset)}'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (AppScope.formFactorOf(context) == FormFactor.television) ...[
              OutlinedButton(
                onPressed: offset <= -600000 ? null : () => change(-1000),
                child: Text(tr('-1 秒')),
              ),
              OutlinedButton(
                onPressed: offset >= 600000 ? null : () => change(1000),
                child: Text(tr('+1 秒')),
              ),
              TextButton(
                onPressed: offset == 0
                    ? null
                    : () => session.setDanmakuOffset(0),
                child: Text(tr('复位')),
              ),
            ] else ...[
              PlayerAction(
                label: tr('-1 秒'),
                text: tr('-1 秒'),
                onPressed: offset <= -600000 ? null : () => change(-1000),
              ),
              PlayerAction(
                label: tr('+1 秒'),
                text: tr('+1 秒'),
                onPressed: offset >= 600000 ? null : () => change(1000),
              ),
              PlayerAction(
                label: tr('复位'),
                text: tr('复位'),
                onPressed: offset == 0
                    ? null
                    : () => session.setDanmakuOffset(0),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _OpenDanmakuSearchDialog extends StatefulWidget {
  const _OpenDanmakuSearchDialog({
    required this.session,
    required this.controller,
  });

  final PlaybackSession session;
  final TextEditingController controller;

  @override
  State<_OpenDanmakuSearchDialog> createState() =>
      _OpenDanmakuSearchDialogState();
}

class _OpenDanmakuSearchDialogState extends State<_OpenDanmakuSearchDialog> {
  List<OpenDanmakuGroup> _groups = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    final keyword = widget.controller.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final groups = await widget.session.danmaku.searchOpen(keyword);
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _loading = false;
        if (groups.isEmpty) _error = tr('没有找到匹配的弹幕剧集');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = tr('开放弹幕搜索失败');
      });
    }
  }

  Future<void> _bind(OpenDanmakuEpisode episode) async {
    setState(() => _loading = true);
    final bound = await widget.session.danmaku.bindOpen(episode);
    if (!mounted) return;
    if (bound) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _loading = false;
        _error = tr('弹幕载入失败');
      });
    }
  }

  @override
  Widget build(BuildContext context) => playerDialog(
    context,
    title: tr('搜索开放弹幕'),
    scrollable: false,
    content: SizedBox(
      width: 520,
      height: 420,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  decoration: InputDecoration(hintText: tr('输入剧名或关键词')),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: tr('搜索'),
                onPressed: _loading ? null : _search,
                icon: const Icon(Icons.search),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(error),
            ),
          Expanded(
            child: ListView(
              children: [
                for (final group in _groups)
                  ExpansionTile(
                    title: Text(group.title),
                    subtitle: Text(tr('{0} 集', [group.episodes.length])),
                    initiallyExpanded: _groups.length == 1,
                    children: [
                      for (final episode in group.episodes)
                        ListTile(
                          title: Text(
                            episode.episodeTitle.isEmpty
                                ? tr('第 {0} 集', [episode.id])
                                : episode.episodeTitle,
                          ),
                          subtitle: Text(episode.label),
                          trailing: const Icon(Icons.link),
                          onTap: _loading ? null : () => _bind(episode),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(tr('关闭')),
      ),
    ],
  );
}

class _DanmakuChoice extends StatelessWidget {
  const _DanmakuChoice({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.swatch,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;
  final Color? swatch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final avatar = swatch == null
        ? null
        : Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: swatch,
              shape: BoxShape.circle,
              border: Border.all(color: colors.outlineVariant),
            ),
          );
    if (AppScope.formFactorOf(context) == FormFactor.television) {
      return ChoiceChip(
        avatar: avatar,
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        shape: const StadiumBorder(),
        onSelected: (_) => onSelected(),
      );
    }
    return CinePressable(
      minWidth: 36,
      minHeight: 38,
      selected: selected,
      semanticLabel: label,
      borderRadius: playerPillRadius,
      haptic: CineHaptic.selection,
      onTap: onSelected,
      child: Container(
        constraints: const BoxConstraints(minHeight: 30),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? colors.primaryContainer
              : AppDesign.of(context).surfaceElevated,
          borderRadius: playerPillRadius,
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            ?avatar,
            Flexible(
              child: Text(
                label,
                style: AppDesign.of(context).meta.copyWith(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? colors.onPrimaryContainer
                      : colors.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog({required this.initial, required this.playerStyle});
  final List<String> initial;
  final bool playerStyle;

  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  late final _controller = TextEditingController();
  late List<String> _words = [...widget.initial];
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final word = _controller.text.trim();
    if (word.isEmpty) return;
    if (word.length > danmakuWordLength) {
      setState(() => _error = tr('单个屏蔽词最多 {0} 个字', [danmakuWordLength]));
      return;
    }
    final key = normalizedSearchText(word);
    if (key.isEmpty) {
      setState(() => _error = tr('只有标点或空格的词无法匹配弹幕'));
      return;
    }
    if (_words.any((entry) => normalizedSearchText(entry) == key)) {
      setState(() => _error = tr('这个词已经在列表里了'));
      return;
    }
    if (_words.length >= danmakuWordLimit) {
      setState(() => _error = tr('最多只能添加 {0} 个屏蔽词', [danmakuWordLimit]));
      return;
    }
    setState(() {
      _words = [..._words, word];
      _error = null;
    });
    _controller.clear();
  }

  void _remove(String word) => setState(() {
    _words = [
      for (final entry in _words)
        if (entry != word) entry,
    ];
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
    final cine = AppScope.formFactorOf(context) != FormFactor.television;
    final player = cine && widget.playerStyle;
    final content = SingleChildScrollView(
      child: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: FormTextField(
                    controller: _controller,
                    maxLength: danmakuWordLength,
                    decoration: InputDecoration(
                      hintText: tr('输入要屏蔽的词'),
                      counterText: '',
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                if (player)
                  PlayerAction(
                    label: tr('添加'),
                    text: tr('添加'),
                    emphasized: true,
                    onPressed: _add,
                  )
                else
                  FilledButton(
                    onPressed: _add,
                    style: cine
                        ? FilledButton.styleFrom(
                            minimumSize: const Size.square(48),
                          )
                        : null,
                    child: Text(tr('添加')),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  error,
                  style: AppDesign.of(
                    context,
                  ).meta.copyWith(color: colors.error),
                ),
              ),
            if (_words.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  tr('还没有屏蔽词'),
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final word in _words)
                        if (player)
                          PlayerAction(
                            label: '${tr('删除')} · $word',
                            text: word,
                            icon: Icons.close_rounded,
                            onPressed: () => _remove(word),
                          )
                        else if (cine)
                          CineFilterPill(
                            label: word,
                            trailingIcon: Icons.close_rounded,
                            semanticLabel: '${tr('删除')} · $word',
                            onPressed: () => _remove(word),
                          )
                        else
                          InputChip(
                            label: Text(word),
                            onDeleted: () => _remove(word),
                          ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (player) {
      return CineDialogPanel(
        title: tr('弹幕屏蔽词'),
        playerStyle: true,
        scrollable: false,
        body: content,
        actions: [
          PlayerAction(
            label: tr('取消'),
            text: tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          PlayerAction(
            label: tr('保存'),
            text: tr('保存'),
            emphasized: true,
            onPressed: () => Navigator.pop(context, _words),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(tr('弹幕屏蔽词')),
      content: content,
      shape: cine
          ? RoundedRectangleBorder(
              borderRadius: playerPanelRadius,
              side: BorderSide(color: design.hairline),
            )
          : null,
      backgroundColor: cine ? design.surfaceCard : null,
      surfaceTintColor: cine ? Colors.transparent : null,
      scrollable: cine,
      insetPadding: cine
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8)
          : null,
      actions: [
        FocusRing(
          radius: CineRadius.radiusPanel,
          child: TextButton(
            onPressed: () => Navigator.pop(context),
            style: cine
                ? TextButton.styleFrom(minimumSize: const Size.square(48))
                : null,
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: CineRadius.radiusPanel,
          child: FilledButton(
            onPressed: () => Navigator.pop(context, _words),
            style: cine
                ? FilledButton.styleFrom(minimumSize: const Size.square(48))
                : null,
            child: Text(tr('保存')),
          ),
        ),
      ],
    );
  }
}
