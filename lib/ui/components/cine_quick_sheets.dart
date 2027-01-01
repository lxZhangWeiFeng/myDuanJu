import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import 'cine_browse.dart';
import 'cine_cards.dart';
import 'cine_collection.dart';
import 'glass_surface.dart';

Future<T?> showCineQuickActions<T>({
  required BuildContext context,
  required String title,
  required FormFactor form,
  required WidgetBuilder builder,
  required WidgetBuilder televisionBuilder,
}) {
  final television = form == FormFactor.television || !useCineUi(context);
  if (!television && isCompactUi(context)) {
    return showGlassBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: AppLayoutWidth.dialog),
      builder: builder,
    );
  }
  return showDialog<T>(
    context: context,
    useRootNavigator: true,
    animationStyle: cineDialogAnimation(context),
    builder: (panel) {
      void cancel() => Navigator.pop(panel);
      if (television) {
        return AlertDialog(
          semanticLabel: title,
          scrollable: true,
          contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          content: SizedBox(width: 360, child: televisionBuilder(panel)),
          actions: [
            FocusRing(
              radius: CineRadius.radiusPanel,
              child: TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: cancel,
                autofocus: true,
                child: Text(tr('取消')),
              ),
            ),
          ],
        );
      }
      return CineDialogPanel(
        title: title,
        body: builder(panel),
        scrollable: false,
        actions: [
          CineFilterPill(autofocus: true, label: tr('取消'), onPressed: cancel),
        ],
      );
    },
  );
}

class CineDramaSheet extends StatelessWidget {
  const CineDramaSheet({
    super.key,
    required this.drama,
    required this.title,
    required this.items,
  });

  final Drama drama;
  final String title;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => CineMenuPanel(
    title: title,
    header: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CineSpace.spaceSM,
      children: [
        ExcludeSemantics(
          child: SizedBox(
            width: 54,
            height: 72,
            child: DramaCover(
              drama: drama,
              radius: CineRadius.radiusBadge,
              details: false,
              exploreBlur: true,
              adaptiveDecode: true,
            ),
          ),
        ),
        Expanded(
          child: _QuickHeader(
            title: drama.title,
            badges: [
              CineBadge(
                label: SourceSite.byId(drama.source).name,
                tone: CineBadgeTone.source,
              ),
              if (!drama.isCollection)
                CineBadge(
                  label: drama.episodes > 0
                      ? tr('共 {0} 集', [drama.episodes])
                      : tr('集数未知'),
                ),
              if (drama.isCollection && drama.remark.isNotEmpty)
                CineBadge(label: drama.remark),
            ],
          ),
        ),
      ],
    ),
    items: items,
  );
}

class CineSourceSheet extends StatelessWidget {
  const CineSourceSheet({
    super.key,
    required this.source,
    required this.current,
    required this.pinned,
    required this.group,
    required this.items,
  });

  final SourceSite source;
  final bool current;
  final bool pinned;
  final String group;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => CineMenuPanel(
    title: tr('站源快捷操作'),
    header: _QuickHeader(
      title: source.name,
      badges: [
        if (current) CineBadge(label: tr('当前站源'), tone: CineBadgeTone.accent),
        if (pinned) CineBadge(label: tr('已置顶'), icon: Icons.push_pin_outlined),
        if (group.isNotEmpty) CineBadge(label: group),
        if (source.adult)
          CineBadge(
            label: tr('限制级'),
            icon: Icons.lock_outline_rounded,
            tone: CineBadgeTone.vip,
          ),
      ],
    ),
    items: items,
  );
}

class _QuickHeader extends StatelessWidget {
  const _QuickHeader({required this.title, required this.badges});

  final String title;
  final List<Widget> badges;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: CineSpace.spaceXS,
    children: [
      Semantics(
        header: true,
        child: Text(
          title,
          style: AppDesign.of(context).sectionTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (badges.isNotEmpty) Wrap(spacing: 6, runSpacing: 4, children: badges),
    ],
  );
}
