import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../models.dart';
import '../../theme/android_design.dart';
import '../../theme/motion.dart';
import '../../widgets/copy_feedback.dart';
import '../../widgets/cover_image.dart';
import '../../widgets/cover_viewer.dart';
import '../../widgets/translated_text.dart';
import '../components/cine_browse.dart';
import '../components/cine_cards.dart';
import '../components/cine_pressable.dart';

class AndroidDetailStage extends StatelessWidget {
  const AndroidDetailStage({
    super.key,
    required this.drama,
    required this.count,
    required this.watch,
    required this.resuming,
    required this.followed,
    required this.canSearchTags,
    required this.canDownload,
    required this.coverTag,
    required this.coverRatio,
    this.landscapeLayout,
    required this.onFollow,
    required this.onMore,
    this.onPlay,
    this.onDownload,
    this.onSearchTag,
  });

  final Drama drama;
  final int count;
  final WatchEntry? watch;
  final int? resuming;
  final bool followed;
  final bool canSearchTags;
  final bool canDownload;
  final String coverTag;
  final double coverRatio;
  final Widget Function(Widget title, Widget info)? landscapeLayout;
  final VoidCallback onFollow;
  final VoidCallback onMore;
  final VoidCallback? onPlay;
  final VoidCallback? onDownload;
  final ValueChanged<String>? onSearchTag;

  static const landscapeInlineWidth = 625.0;

  @override
  Widget build(BuildContext context) {
    final actions = _actions(context);
    final tags = drama.tags.isNotEmpty || drama.category.trim().isNotEmpty
        ? _tags(context)
        : null;
    if (landscapeLayout case final layout?) {
      return layout(
        _headline(context),
        Column(
          spacing: CineSpace.spaceLG,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_metadata(), actions, ?tags],
        ),
      );
    }
    return Column(
      spacing: CineSpace.spaceLG,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_coverAndTitle(context), actions, ?tags],
    );
  }

  Widget _coverAndTitle(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final landscape =
          CoverAspectCache.classify(coverRatio) == CoverOrientation.landscape;
      final inline =
          width >= (landscape ? landscapeInlineWidth : 282) &&
          MediaQuery.textScalerOf(context).scale(26) < 44;
      final coverWidth = landscape
          ? math.min(width, inline ? 320.0 : 520.0)
          : math.min(width, (width * (inline ? .34 : .44)).clamp(104.0, 200.0));
      final cover = _poster(context, coverWidth, coverRatio.clamp(.58, 2.0));
      final info = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CineSpace.spaceXS,
        children: [_headline(context), _metadata()],
      );
      if (inline) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CineSpace.spaceMD,
          children: [
            cover,
            Expanded(child: info),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CineSpace.spaceMD,
        children: [cover, info],
      );
    },
  );

  Widget _poster(BuildContext context, double width, double ratio) {
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));
    final label = tr('查看高清封面');
    return SizedBox(
      width: width,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: CinePressable(
          borderRadius: radius,
          semanticLabel: label,
          onTap: () => showCoverViewer(context, drama, heroTag: coverTag),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: Color(0x43000000),
                  offset: Offset(0, 8),
                  blurRadius: 22,
                ),
              ],
            ),
            child: Hero(
              tag: coverTag,
              child: AspectRatio(
                aspectRatio: ratio,
                child: DramaCover(
                  drama: drama,
                  radius: CineRadius.radiusMD,
                  details: false,
                  smartFill: true,
                  adaptiveDecode: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _headline(BuildContext context) {
    final design = AndroidDesign.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CineSpace.spaceXS,
      children: [
        Semantics(
          header: true,
          child: CinePressable(
            onLongPress: () =>
                copyWithFeedback(context, drama.title, tr('已复制剧名')),
            semanticHint: tr('长按或右键复制剧名'),
            child: Text(
              drama.title,
              style: design.displayTitle,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        TranslatedText(drama.title, style: design.meta, maxLines: 2),
      ],
    );
  }

  Widget _metadata() => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: [
      CineBadge(
        label: SourceSite.byId(drama.source).name,
        tone: CineBadgeTone.source,
      ),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        CineBadge(label: drama.releaseLabel),
      if (count > 0) CineBadge(label: tr('共 {0} 集', [count])),
      if (drama.score.isNotEmpty)
        CineBadge(
          label: drama.score,
          icon: Icons.star_rounded,
          tone: CineBadgeTone.accent,
          semanticLabel: tr('评分 {0}', [drama.score]),
        ),
      if (drama.heat.isNotEmpty)
        CineBadge(
          label: drama.heat,
          icon: Icons.local_fire_department_rounded,
          semanticLabel: tr('热度：{0}', [drama.heat]),
        ),
      if (drama.views.isNotEmpty && drama.views != '0')
        CineBadge(label: tr('播放 {0}', [drama.views])),
      if (drama.onlineDate.isNotEmpty)
        CineBadge(label: tr('{0} 上线', [drama.onlineDate])),
      if (drama.category.isNotEmpty) CineBadge(label: drama.category),
      if (drama.vip)
        CineBadge(
          label: 'VIP',
          tone: CineBadgeTone.vip,
          semanticLabel: tr('VIP 内容'),
        )
      else if (drama.source == 'huangdou')
        CineBadge(
          label: drama.vipStatus == null ? tr('VIP 状态待补齐') : tr('免费内容'),
        ),
    ],
  );

  Widget _actions(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final actions = [
      CineRoundAction(
        key: const ValueKey('follow-toggle'),
        icon: followed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
        label: followed ? tr('取消追剧') : tr('追剧'),
        selected: followed,
        optical: true,
        haptic: CineHaptic.none,
        onPressed: onFollow,
      ),
      if (canDownload)
        CineRoundAction(
          icon: Icons.download_rounded,
          label: tr('下载选集'),
          optical: true,
          onPressed: onDownload,
        ),
      CineRoundAction(
        icon: Icons.more_horiz_rounded,
        label: tr('更多操作'),
        optical: true,
        onPressed: onMore,
      ),
    ];
    final resume = resuming;
    final entry = watch;
    final label = resume == null ? tr('立即播放') : tr('继续第 {0} 集', [resume]);
    final progress = entry == null
        ? null
        : entry.finished
        ? tr('已看完第 {0} 集', [entry.episode])
        : tr('上次：第 {0} 集 · {1}', [entry.episode, _time(entry.position)]);
    final play = FilledButton(
      key: const ValueKey('detail-play'),
      onPressed: onPlay,
      style: FilledButton.styleFrom(
        minimumSize: const Size(44, 38),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      child: Row(
        spacing: 8,
        children: [
          const Icon(Icons.play_arrow_rounded, size: 20),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: tabular(
                    design.cardTitle,
                  ).copyWith(color: onPlay == null ? null : colors.onPrimary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (progress != null)
                  Text(
                    progress,
                    style: tabular(design.meta).copyWith(
                      color: onPlay == null
                          ? null
                          : colors.onPrimary.withValues(alpha: .9),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final textSize = MediaQuery.textScalerOf(context).scale(13.5);
        const gap = 6.0;
        final playWidth = constraints.maxWidth - actions.length * (40 + gap);
        if (playWidth >= 48 + textSize * 8) {
          return Row(
            spacing: gap,
            children: [
              Expanded(child: play),
              ...actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [
            play,
            Wrap(spacing: gap, runSpacing: gap, children: actions),
          ],
        );
      },
    );
  }

  Widget _tags(BuildContext context) {
    final tags = {drama.category.trim(), ...drama.tags.map((tag) => tag.trim())}
      ..remove('');
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final tag in tags.take(12))
          TranslatedText(
            tag,
            placeholder: _tag(context, tag, tag),
            builder: (text) => _tag(context, tag, '$tag · $text'),
          ),
      ],
    );
  }

  Widget _tag(BuildContext context, String tag, String label) => CineFilterPill(
    label: label,
    icon: canSearchTags ? Icons.tag_rounded : null,
    semanticHint: canSearchTags ? tr('点按搜索标签，长按或右键复制') : tr('长按或右键复制标签'),
    onPressed: canSearchTags ? () => onSearchTag?.call(tag) : null,
    onLongPress: () => copyWithFeedback(context, tag, tr('已复制「{0}」', [tag])),
  );

  String _time(double position) {
    if (!position.isFinite || position <= 0) return '0:00';
    final seconds = position.floor();
    final minutes = seconds ~/ 60;
    return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}

class AndroidDetailAmbience extends StatelessWidget {
  const AndroidDetailAmbience({super.key, required this.drama});

  final Drama drama;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    if (MediaQuery.highContrastOf(context)) {
      return ColoredBox(color: design.canvas);
    }
    final colors = Theme.of(context).colorScheme;
    final tint = Color.lerp(design.canvas, colors.primaryContainer, .22)!;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            bottom: CineSpace.spaceXXS,
            child: ClipRect(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: 28,
                  sigmaY: 28,
                  tileMode: TileMode.clamp,
                ),
                child: DramaCover(
                  drama: drama,
                  radius: 0,
                  details: false,
                  adaptiveDecode: true,
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tint.withValues(alpha: .80),
                  tint.withValues(alpha: .68),
                  design.canvas.withValues(alpha: .9),
                  design.canvas,
                ],
                stops: const [0, .28, .70, .90],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AndroidSynopsisCard extends StatefulWidget {
  const AndroidSynopsisCard({super.key, required this.synopsis});

  final String synopsis;

  @override
  State<AndroidSynopsisCard> createState() => _AndroidSynopsisCardState();
}

class _AndroidSynopsisCardState extends State<AndroidSynopsisCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final body = design.body.copyWith(color: design.textSecondary);
    final english = body.copyWith(fontStyle: FontStyle.italic);
    final synopsis = widget.synopsis;
    Widget content(String? translation) => LayoutBuilder(
      builder: (context, constraints) {
        final overflow =
            _exceeds(synopsis, body, constraints.maxWidth) ||
            (translation != null &&
                _exceeds(translation, english, constraints.maxWidth));
        Widget paragraph(String text, TextStyle style) => Text(
          text,
          style: style,
          maxLines: _expanded ? null : 3,
          overflow: _expanded ? null : TextOverflow.ellipsis,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            CinePressable(
              expand: true,
              semanticHint: tr('长按复制简介'),
              onLongPress: () =>
                  copyWithFeedback(context, synopsis, tr('已复制简介')),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 5,
                  children: [
                    paragraph(synopsis, body),
                    if (translation != null) paragraph(translation, english),
                  ],
                ),
              ),
            ),
            if (_expanded || overflow)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: CineFilterPill(
                  label: _expanded ? tr('收起简介') : tr('展开简介'),
                  icon: _expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
              ),
          ],
        );
      },
    );
    return CineGroupedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          CineSectionHeader(title: tr('简介')),
          AnimatedSize(
            alignment: Alignment.topCenter,
            duration: Motion.of(context, Motion.medium),
            curve: Motion.standard,
            child: TranslatedText(
              synopsis,
              placeholder: content(null),
              builder: content,
            ),
          ),
        ],
      ),
    );
  }

  bool _exceeds(String text, TextStyle style, double width) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: 3,
    )..layout(maxWidth: width);
    final result = painter.didExceedMaxLines;
    painter.dispose();
    return result;
  }
}
