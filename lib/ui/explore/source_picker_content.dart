import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../../source_organization.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/source_health_badge.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_pressable.dart';

class CineSourcePicker extends StatelessWidget {
  const CineSourcePicker({
    super.key,
    required this.sources,
    required this.healthIds,
    required this.current,
    required this.selected,
    required this.pinned,
    required this.groupOf,
    required this.query,
    required this.searchable,
    required this.organizing,
    required this.busy,
    required this.onQueryChanged,
    required this.onSelect,
    required this.onClose,
    this.onManage,
    this.onOrganize,
    this.onQuickActions,
    required this.footer,
    this.sheet = true,
  });

  final List<SourceSite> sources;
  final List<String> healthIds;
  final String current;
  final Set<String> selected;
  final Set<String> pinned;
  final String Function(String) groupOf;
  final TextEditingController query;
  final bool searchable;
  final bool organizing;
  final bool busy;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<SourceSite> onSelect;
  final VoidCallback onClose;
  final VoidCallback? onManage;
  final VoidCallback? onOrganize;
  final ValueChanged<SourceSite>? onQuickActions;
  final Widget footer;
  final bool sheet;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final header = _header(context);
          final grids = _grids(context, constraints.maxWidth);
          final inline =
              constraints.maxHeight <
              280 + 6 * MediaQuery.textScalerOf(context).scale(14);
          final list = CustomScrollView(
            primary: false,
            shrinkWrap: !sheet,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverToBoxAdapter(child: header),
              ...grids,
              if (inline && organizing) SliverToBoxAdapter(child: footer),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: sheet ? MainAxisSize.max : MainAxisSize.min,
            children: [
              Flexible(fit: sheet ? FlexFit.tight : FlexFit.loose, child: list),
              if (organizing && !inline) footer,
            ],
          );
        },
      ),
    );
    return sheet
        ? FractionallySizedBox(heightFactor: .85, child: content)
        : content;
  }

  Widget _header(BuildContext context) {
    final design = AppDesign.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        organizing ? tr('整理站源') : tr('全部站源'),
                        style: design.pageTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Semantics(
                      liveRegion: organizing,
                      child: Text(
                        organizing
                            ? selected.isEmpty
                                  ? tr('点选要卸载的站源')
                                  : tr('已选 {0} 个', [selected.length])
                            : tr('{0} 个', [sources.length]),
                        style: tabular(design.meta),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              if (!organizing)
                SourceHealthButton(ids: healthIds, iconOnly: true),
              CineRoundAction(
                icon: Icons.close_rounded,
                label: tr('关闭面板'),
                onPressed: busy ? null : onClose,
              ),
            ],
          ),
          if (searchable)
            CineSearchInput(
              controller: query,
              hint: tr('搜索站源（支持拼音）'),
              enabled: !busy,
              onChanged: onQueryChanged,
              onSubmitted: (_) => FocusScope.of(context).unfocus(),
            ),
          if (onManage != null)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                CineFilterPill(
                  label: organizing ? tr('完成') : tr('整理'),
                  icon: organizing
                      ? Icons.check_rounded
                      : Icons.checklist_rounded,
                  selected: organizing,
                  onPressed: busy ? null : onOrganize,
                ),
                CineFilterPill(
                  label: tr('管理站源'),
                  icon: Icons.tune_rounded,
                  onPressed: busy ? null : onManage,
                ),
              ],
            ),
        ],
      ),
    );
  }

  List<Widget> _grids(BuildContext context, double width) {
    final sections = groupSourceItems(
      sources,
      idOf: (site) => site.id,
      isAdult: (site) => site.adult,
      pinned: pinned,
      customGroupOf: groupOf,
      builtInGroupOf: (id) => SourceSite.byId(id).groupLabel,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final columns = (width / (scaler.scale(13.5) > 22 ? 180 : 120))
        .floor()
        .clamp(1, 5);
    final title = AppDesign.of(context).cardTitle;
    final titleHeight = scaler.scale(title.fontSize!) * title.height!;
    final badgeHeight = organizing
        ? 0.0
        : SourceHealthBadge.compactHeight(context);
    final extent = 6 + titleHeight.ceilToDouble() + badgeHeight;
    return [
      if (sources.isEmpty)
        SliverToBoxAdapter(
          child: CineEmptyState(
            icon: Icons.search_off_rounded,
            title: tr('没有匹配的站源'),
            description: tr('换个关键词试试'),
          ),
        ),
      for (final entry in sections.entries) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 8),
            child: CineSectionHeader(title: sourceSectionTitle(entry.key)),
          ),
        ),
        SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: extent.clamp(42.0, double.infinity),
            mainAxisSpacing: 6,
            crossAxisSpacing: 8,
          ),
          itemCount: entry.value.length,
          itemBuilder: (context, index) {
            final site = entry.value[index];
            return _SourceChip(
              key: ValueKey(site.id),
              site: site,
              current: current == site.id,
              checked: organizing ? selected.contains(site.id) : null,
              onSelect: busy ? null : () => onSelect(site),
              onMore: busy || onQuickActions == null || organizing
                  ? null
                  : () => onQuickActions!(site),
            );
          },
        ),
      ],
    ];
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({
    super.key,
    required this.site,
    required this.current,
    required this.checked,
    this.onSelect,
    this.onMore,
  });

  final SourceSite site;
  final bool current;
  final bool? checked;
  final VoidCallback? onSelect;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final active = checked ?? current;
    final ink = checked == true
        ? colors.onErrorContainer
        : active
        ? colors.onPrimaryContainer
        : design.textPrimary;
    final metadata = [
      site.name,
      if (site.adult) tr('限制级'),
      if (current) tr('当前站源'),
    ];
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusSM));
    return CinePressable(
      expand: true,
      minHeight: 42,
      borderRadius: radius,
      selected: checked == null ? current : null,
      checked: checked,
      semanticLabel: metadata.join(' · '),
      semanticHint: onMore == null ? null : tr('长按或右键查看更多操作'),
      onTap: onSelect,
      onLongPress: onMore,
      haptic: CineHaptic.none,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: checked == true
              ? colors.errorContainer
              : active
              ? Color.lerp(design.surfaceCard, colors.primaryContainer, .68)
              : design.surfaceCard,
          borderRadius: radius,
          border: Border.all(
            color: checked == true
                ? colors.error
                : active
                ? colors.primary
                : design.hairline,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: 6,
              children: [
                if (checked != null)
                  Icon(
                    checked!
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: CineIconSize.sm,
                    color: ink,
                  )
                else if (current)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                Expanded(
                  child: Text(
                    site.name,
                    style: design.cardTitle.copyWith(color: ink),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (site.adult)
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 12,
                    color: colors.error,
                  ),
              ],
            ),
            if (checked == null) SourceHealthBadge(id: site.id, compact: true),
          ],
        ),
      ),
    );
  }
}
