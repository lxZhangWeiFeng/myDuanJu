import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_organization.dart';
import 'source_picker_content.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../modules/module_uninstall.dart';
import '../widgets/choice_panel.dart';
import '../widgets/focus_ring.dart';
import '../widgets/source_health_badge.dart';
import 'source_quick_sheet.dart';

class SourcePickerPanel extends StatefulWidget {
  const SourcePickerPanel({
    super.key,
    required this.store,
    required this.form,
    required this.sheet,
    required this.messenger,
    required this.onManage,
  });

  final LocalStore store;
  final FormFactor form;
  final bool sheet;
  final ScaffoldMessengerState? messenger;
  final VoidCallback onManage;

  @override
  State<SourcePickerPanel> createState() => _SourcePickerPanelState();
}

class _SourcePickerPanelState extends State<SourcePickerPanel> {
  final _query = TextEditingController();
  final _selected = <String>{};
  late final bool _searchable;
  late int _profileEpoch;
  bool _organizing = false;
  bool _busy = false;
  bool _closeScheduled = false;
  bool _closed = false;

  bool get _canManage => widget.store.profile.admin && !widget.store.locked;

  @override
  void initState() {
    super.initState();
    _searchable =
        widget.store.sources.length >= 8 &&
        widget.form != FormFactor.television;
    _profileEpoch = widget.store.profileEpoch;
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _close([String? source]) {
    if (_closed) return;
    _closed = true;
    Navigator.pop(context, source);
  }

  void _closeWhenEmpty() {
    if (_busy || _closed || _closeScheduled) return;
    _closeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _closeScheduled = false;
      if (!mounted || _busy || _closed || widget.store.sources.isNotEmpty) {
        return;
      }
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      if (route.isCurrent) {
        _close();
      } else {
        _closed = true;
        route.navigator?.removeRoute(route);
      }
    });
  }

  void _setOrganizing(bool value) {
    if (_busy || !_canManage) return;
    HapticFeedback.selectionClick();
    setState(() {
      _organizing = value;
      _selected.clear();
    });
  }

  void _select(SourceSite source) {
    if (_busy || !widget.store.allowsSource(source.id)) return;
    if (_organizing) {
      HapticFeedback.selectionClick();
      setState(() {
        if (!_selected.remove(source.id)) _selected.add(source.id);
      });
    } else {
      if (widget.store.source != source.id) HapticFeedback.selectionClick();
      _close(source.id);
    }
  }

  void _manage() {
    if (_busy || !_canManage) return;
    _close();
    widget.onManage();
  }

  Future<void> _runManagement(Future<void> Function() action) async {
    if (_busy || !_canManage) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (failure) {
      final messenger = widget.messenger;
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(tr('站源操作失败：{0}', [failure]))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall(List<SourceSite> sources) async {
    final result = await uninstallSourcesWithConfirm(
      context,
      widget.store,
      sources,
      messenger: widget.messenger,
    );
    if (mounted && result != null) _selected.removeAll(result.removedIds);
  }

  Future<void> _showQuickActions(SourceSite source) => _runManagement(() async {
    final epoch = widget.store.profileEpoch;
    final action = await showSourceQuickActions(
      context,
      widget.store,
      source,
      form: widget.form,
    );
    if (!mounted ||
        !_canManage ||
        epoch != widget.store.profileEpoch ||
        !widget.store.allowsSource(source.id)) {
      return;
    }
    switch (action) {
      case SourceQuickAction.pin:
        await widget.store.setSourcePinned(
          source.id,
          !widget.store.isSourcePinned(source.id),
        );
      case SourceQuickAction.uninstall:
        await _uninstall([source]);
      case null:
        break;
    }
  });

  List<Widget> _grids(List<SourceSite> sources, Set<String> visibleIds) {
    final store = widget.store;
    const spacing = 12.0;
    final sections = groupSourceItems(
      sources,
      idOf: (site) => site.id,
      isAdult: (site) => site.adult,
      pinned: store.pinnedSources,
      customGroupOf: store.sourceGroupOf,
      builtInGroupOf: (id) => SourceSite.byId(id).groupLabel,
    );
    final grouped =
        sections.length > 1 ||
        sections.keys.any(
          (key) =>
              key.kind == SourceSectionKind.pinned ||
              key.kind == SourceSectionKind.named,
        );
    final visibleSections = {
      for (final section in sections.entries)
        if (section.value.any((source) => visibleIds.contains(source.id)))
          section.key: [
            for (final source in section.value)
              if (visibleIds.contains(source.id)) source,
          ],
    };
    const padding = EdgeInsets.all(12);
    final title = _SourceCell.titleStyle();
    final scaler = MediaQuery.textScalerOf(context);
    final titleHeight = scaler.scale(title.fontSize!) * title.height!;
    final badgeHeight = _organizing
        ? 0.0
        : SourceHealthBadge.compactHeight(context);
    final extent = 2 + titleHeight.ceilToDouble() + badgeHeight;
    final delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: ChoiceGrid.sources.television,
      mainAxisSpacing: spacing,
      crossAxisSpacing: spacing,
      mainAxisExtent: math.max(48.0, extent),
    );
    return [
      for (final section in visibleSections.entries) ...[
        if (grouped)
          SliverToBoxAdapter(
            child: Padding(
              padding: padding.copyWith(bottom: 2),
              child: Semantics(
                header: true,
                child: Text(
                  sourceSectionTitle(section.key),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: padding,
          sliver: SliverGrid.builder(
            gridDelegate: delegate,
            itemCount: section.value.length,
            itemBuilder: (_, index) {
              final source = section.value[index];
              return _SourceCell(
                key: ValueKey(source.id),
                source: source,
                current: source.id == store.source,
                organizing: _organizing,
                checked: _selected.contains(source.id),
                onTap: _busy ? null : () => _select(source),
                onMore: _canManage && !_busy && !_organizing
                    ? () => _showQuickActions(source)
                    : null,
              );
            },
          ),
        ),
      ],
      if (visibleIds.isEmpty && _query.text.trim().isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(padding: padding, child: Text(tr('没有匹配的站源'))),
        ),
    ];
  }

  Widget _header(int count) {
    final theme = Theme.of(context);
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            _organizing ? tr('整理站源') : tr('全部站源'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Semantics(
          liveRegion: _organizing,
          child: Text(
            _organizing
                ? _selected.isEmpty
                      ? tr('点选要卸载的站源')
                      : tr('已选 {0} 个', [_selected.length])
                : tr('{0} 个', [count]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
    final actions = [
      if (!_organizing)
        SourceHealthButton(
          ids: widget.store.sources.map((site) => site.id).toList(),
          iconOnly: true,
        ),
      if (_canManage)
        FocusRing(
          radius: 999,
          child: TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: _busy ? null : () => _setOrganizing(!_organizing),
            child: Text(_organizing ? tr('完成') : tr('整理')),
          ),
        ),
      if (_searchable && _canManage)
        FocusRing(
          radius: 24,
          child: IconButton(
            tooltip: tr('管理站源'),
            style: IconButton.styleFrom(minimumSize: const Size.square(48)),
            onPressed: _busy ? null : _manage,
            icon: const Icon(Icons.tune_rounded),
          ),
        ),
    ];
    final close = FocusRing(
      radius: 24,
      child: IconButton(
        tooltip: tr('关闭面板'),
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
        onPressed: _busy ? null : _close,
        icon: const Icon(Icons.close_rounded),
      ),
    );
    return Row(
      children: [
        Expanded(child: title),
        ...actions,
        close,
      ],
    );
  }

  Widget _footer({bool includeManage = true}) {
    final colors = Theme.of(context).colorScheme;
    final cinema = useCineUi(context);
    final buttonSize = cinema ? const Size(44, 36) : const Size(48, 48);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (includeManage && !_searchable && _canManage)
          Align(
            alignment: Alignment.centerLeft,
            child: FocusRing(
              radius: 999,
              child: TextButton.icon(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _busy ? null : _manage,
                icon: const Icon(Icons.tune_rounded),
                label: Text(tr('管理站源')),
              ),
            ),
          ),
        if (_organizing) ...[
          const Divider(height: 16),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 4,
            children: [
              FocusRing(
                radius: cinema ? 11 : 999,
                child: TextButton(
                  style: TextButton.styleFrom(minimumSize: buttonSize),
                  onPressed: _busy || _selected.isEmpty
                      ? null
                      : () => setState(_selected.clear),
                  child: Text(tr('清空选择')),
                ),
              ),
              FocusRing(
                radius: cinema ? 11 : 999,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: buttonSize,
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  ),
                  onPressed: _busy || _selected.isEmpty
                      ? null
                      : () => _runManagement(
                          () => _uninstall([
                            for (final source in widget.store.sources)
                              if (_selected.contains(source.id)) source,
                          ]),
                        ),
                  icon: _busy
                      ? SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.onSurface.withValues(alpha: 0.38),
                          ),
                        )
                      : const Icon(Icons.delete_outline_rounded),
                  label: Text(
                    _busy
                        ? tr('正在卸载…')
                        : _selected.isEmpty
                        ? tr('卸载所选')
                        : tr('卸载 ({0})', [_selected.length]),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _layout(List<SourceSite> sources) {
    final query = _query.text.trim();
    final filtered = query.isEmpty
        ? sources
        : [
            for (final source in sources)
              if (matchesSourceKeywords(
                sourceSearchKeywords(source.name, [
                  source.id,
                  source.description,
                  widget.store.sourceGroupOf(source.id),
                  source.groupLabel,
                ]),
                query,
              ))
                source,
          ];
    if (useCineUi(context)) {
      return CineSourcePicker(
        sheet: widget.sheet,
        sources: filtered,
        healthIds: sources.map((site) => site.id).toList(),
        current: widget.store.source,
        selected: _selected,
        pinned: widget.store.pinnedSources,
        groupOf: widget.store.sourceGroupOf,
        query: _query,
        searchable: sources.length >= 8 || _query.text.isNotEmpty,
        organizing: _organizing,
        busy: _busy,
        onQueryChanged: (_) => setState(() {}),
        onSelect: _select,
        onClose: _close,
        onManage: _canManage ? _manage : null,
        onOrganize: _canManage ? () => _setOrganizing(!_organizing) : null,
        onQuickActions: _canManage ? _showQuickActions : null,
        footer: _footer(includeManage: false),
      );
    }
    final header = _header(filtered.length);
    final footer = _footer();
    final grids = _grids(sources, filtered.map((source) => source.id).toSet());
    final scroll = CustomScrollView(
      primary: false,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: grids,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 36, 48, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: 20),
          Expanded(child: scroll),
          footer,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store.sessionListenable,
      widget.store.sourceListenable,
    ]),
    builder: (context, _) {
      final sources = widget.store.sources;
      if (!_canManage || _profileEpoch != widget.store.profileEpoch) {
        _organizing = false;
        _selected.clear();
      }
      _profileEpoch = widget.store.profileEpoch;
      _selected.retainAll(sources.map((source) => source.id));
      if (sources.isEmpty) _closeWhenEmpty();
      return PopScope<String>(
        canPop: !_organizing && !_busy,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _organizing && !_busy) _setOrganizing(false);
        },
        child: _layout(sources),
      );
    },
  );
}

class _SourceCell extends StatefulWidget {
  const _SourceCell({
    super.key,
    required this.source,
    required this.current,
    required this.organizing,
    required this.checked,
    required this.onTap,
    required this.onMore,
  });

  final SourceSite source;
  final bool current;
  final bool organizing;
  final bool checked;
  final VoidCallback? onTap;
  final VoidCallback? onMore;

  static TextStyle titleStyle() => const TextStyle(fontSize: 15, height: 1.25);

  @override
  State<_SourceCell> createState() => _SourceCellState();
}

class _SourceCellState extends State<_SourceCell> {
  Timer? _hold;
  LogicalKeyboardKey? _heldKey;
  bool _longPressed = false;

  void _cancelHold() {
    _hold?.cancel();
    _hold = null;
    _heldKey = null;
    _longPressed = false;
  }

  @override
  void didUpdateWidget(_SourceCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null || widget.organizing != oldWidget.organizing) {
      _cancelHold();
    }
  }

  @override
  void dispose() {
    _cancelHold();
    super.dispose();
  }

  void _showMore({bool haptic = false}) {
    if (widget.onMore == null) return;
    if (haptic) HapticFeedback.mediumImpact();
    widget.onMore!();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!{
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.gameButtonA,
    }.contains(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && _heldKey == null) {
      _heldKey = event.logicalKey;
      _longPressed = false;
      if (widget.onMore != null) {
        _hold = Timer(const Duration(milliseconds: 500), () {
          if (!mounted || widget.onMore == null) return;
          _longPressed = true;
          _showMore(haptic: true);
        });
      }
    } else if (event is KeyUpEvent && event.logicalKey == _heldKey) {
      final activate = !_longPressed;
      _cancelHold();
      if (activate) widget.onTap?.call();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = widget.organizing ? widget.checked : widget.current;
    const radius = 14.0;
    final foreground = selected
        ? widget.organizing
              ? colors.onErrorContainer
              : colors.onSecondaryContainer
        : colors.onSurface;
    return Semantics(
      checked: widget.organizing ? widget.checked : null,
      selected: widget.organizing ? null : widget.current,
      child: FocusRing(
        radius: radius,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (focused) {
            if (!focused) _cancelHold();
          },
          onKeyEvent: _handleKey,
          child: GestureDetector(
            onSecondaryTap: widget.onMore == null ? null : () => _showMore(),
            child: Material(
              color: selected
                  ? widget.organizing
                        ? colors.errorContainer
                        : colors.secondaryContainer
                  : Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(radius),
                side: selected && !widget.organizing
                    ? BorderSide.none
                    : BorderSide(
                        color: selected ? colors.error : colors.outlineVariant,
                      ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                autofocus: widget.current,
                focusColor: Colors.transparent,
                onTap: widget.onTap,
                onLongPress: widget.onMore == null
                    ? null
                    : () => _showMore(haptic: true),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 4,
                    children: [
                      if (widget.organizing)
                        ExcludeSemantics(
                          child: Icon(
                            widget.checked
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: widget.checked
                                ? colors.error
                                : colors.onSurfaceVariant,
                            size: CineIconSize.md,
                          ),
                        ),
                      Flexible(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              widget.source.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _SourceCell.titleStyle().copyWith(
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: foreground,
                              ),
                            ),
                            if (!widget.organizing)
                              SourceHealthBadge(
                                id: widget.source.id,
                                compact: true,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
