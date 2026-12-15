import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../android/components/cine_cards.dart';
import '../android/components/cine_pressable.dart';
import '../android/player/android_player_chrome.dart';
import '../theme/android_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/slider_tile.dart';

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
      ),
    );
  }

  Future<void> _editWords(BuildContext context) async {
    final playerStyle = session != null && isAndroidUi(context);
    final words = await showDialog<List<String>>(
      context: context,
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
    final label = TextStyle(
      fontSize: 13,
      height: 1.4,
      color: colors.onSurfaceVariant,
    );
    final cine = isAndroidUi(context);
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
          Align(
            alignment: Alignment.centerLeft,
            child: cine
                ? session != null
                      ? AndroidPlayerAction(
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
                    radius: 20,
                    child: OutlinedButton.icon(
                      onPressed: () => _editWords(context),
                      icon: const Icon(Icons.filter_alt_outlined, size: 18),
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
            _androidGroup(context, title, items)
          else ...[
            _section(context, title),
            ...items,
          ],
      ],
    );
  }

  Widget _androidGroup(BuildContext context, String title, List<Widget> items) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: AndroidDesign.of(context).sectionTitle),
        ),
        const SizedBox(height: 8),
        ...items,
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: session == null
          ? CineGroupedCard(child: content)
          : AndroidPlayerGlass(
              padding: const EdgeInsets.all(10),
              child: content,
            ),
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
    if (!isAndroidUi(context)) {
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
      selected: selected,
      semanticLabel: label,
      borderRadius: playerPillRadius,
      haptic: CineHaptic.selection,
      onTap: onSelected,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected
              ? colors.primaryContainer
              : AndroidDesign.of(context).surfaceElevated,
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
                style: TextStyle(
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
    final design = AndroidDesign.of(context);
    final cine = isAndroidUi(context);
    final player = cine && widget.playerStyle;
    return AlertDialog(
      title: Text(tr('弹幕屏蔽词')),
      shape: cine
          ? RoundedRectangleBorder(
              borderRadius: playerPanelRadius,
              side: BorderSide(
                color: player && !MediaQuery.highContrastOf(context)
                    ? design.playerGlassRim
                    : design.hairline,
              ),
            )
          : null,
      backgroundColor: cine
          ? player && !MediaQuery.highContrastOf(context)
                ? design.playerGlassFill
                : design.surfaceCard
          : null,
      surfaceTintColor: cine ? Colors.transparent : null,
      scrollable: cine,
      insetPadding: cine
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8)
          : null,
      content: SingleChildScrollView(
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
                    AndroidPlayerAction(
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
                    style: TextStyle(fontSize: 13, color: colors.error),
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
                            AndroidPlayerAction(
                              label: '${tr('删除')} · $word',
                              text: word,
                              icon: Icons.close_rounded,
                              onPressed: () => _remove(word),
                            )
                          else if (cine)
                            CinePressable(
                              semanticLabel: '${tr('删除')} · $word',
                              borderRadius: playerPillRadius,
                              onTap: () => _remove(word),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                child: Text(
                                  '$word ×',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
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
      ),
      actions: player
          ? [
              AndroidPlayerAction(
                label: tr('取消'),
                text: tr('取消'),
                onPressed: () => Navigator.pop(context),
              ),
              AndroidPlayerAction(
                label: tr('保存'),
                text: tr('保存'),
                emphasized: true,
                onPressed: () => Navigator.pop(context, _words),
              ),
            ]
          : [
              FocusRing(
                radius: 20,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  style: cine
                      ? TextButton.styleFrom(minimumSize: const Size.square(48))
                      : null,
                  child: Text(tr('取消')),
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, _words),
                  style: cine
                      ? FilledButton.styleFrom(
                          minimumSize: const Size.square(48),
                        )
                      : null,
                  child: Text(tr('保存')),
                ),
              ),
            ],
    );
  }
}
