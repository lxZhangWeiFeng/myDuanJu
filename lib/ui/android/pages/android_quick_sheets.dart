import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../models.dart';
import '../../theme/android_design.dart';
import '../../widgets/cover_image.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';

class AndroidDramaSheet extends StatelessWidget {
  const AndroidDramaSheet({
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
            width: 46,
            height: 62,
            child: DramaCover(
              drama: drama,
              radius: CineRadius.radiusXS,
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
              CineBadge(
                label: drama.episodes > 0
                    ? tr('共 {0} 集', [drama.episodes])
                    : tr('集数未知'),
              ),
            ],
          ),
        ),
      ],
    ),
    items: items,
  );
}

class AndroidSourceSheet extends StatelessWidget {
  const AndroidSourceSheet({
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
    spacing: 6,
    children: [
      Semantics(
        header: true,
        child: Text(
          title,
          style: AndroidDesign.of(context).sectionTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (badges.isNotEmpty) Wrap(spacing: 6, runSpacing: 4, children: badges),
    ],
  );
}
