import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_design.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';
import '../widgets/translated_text.dart';
import 'cine_cards.dart';
import 'cine_pressable.dart';

const _posterRadius = BorderRadius.all(
  Radius.circular(CineRadius.radiusPoster),
);
const _magazineRadius = BorderRadius.all(
  Radius.circular(CineRadius.radiusCard),
);

String _episodeCaption(Drama drama, {bool preferBadge = true}) {
  final badge = drama.badge.trim();
  if (preferBadge && badge.isNotEmpty) return badge;
  return [
    if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
    if (badge.isNotEmpty)
      badge
    else if (drama.releaseStatus == 'ongoing' ||
        drama.releaseStatus == 'finished' ||
        drama.releaseStatus == 'completed')
      drama.releaseLabel,
  ].join(' · ');
}

class CinePosterFrame extends StatefulWidget {
  const CinePosterFrame({
    super.key,
    required this.child,
    this.borderRadius = _posterRadius,
    this.highlighted = false,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool highlighted;

  @override
  State<CinePosterFrame> createState() => _CinePosterFrameState();
}

class _CinePosterFrameState extends State<CinePosterFrame> {
  bool _hovered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!isDesktopUi(context)) _hovered = false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final design = AppDesign.of(context);
    final accent = theme.colorScheme.primary;
    final radius = widget.borderRadius;
    final rim = widget.highlighted
        ? accent
        : _hovered
        ? Color.lerp(design.posterRim, theme.colorScheme.onSurface, .38)!
        : design.posterRim;
    final art = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          CineShadow.poster(theme.brightness),
          if (widget.highlighted)
            BoxShadow(color: accent.withValues(alpha: .25), blurRadius: 12),
        ],
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: rim, width: widget.highlighted ? 2 : 1),
        ),
        child: ClipRRect(borderRadius: radius, child: widget.child),
      ),
    );
    if (!isDesktopUi(context)) return art;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered && !Motion.reduced(context) ? 1.02 : 1,
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        child: art,
      ),
    );
  }
}

class CinePosterTile extends StatelessWidget {
  const CinePosterTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.onLongPress,
    this.autofocus = false,
    this.subtitle,
    this.sourceLabel,
    this.rank,
    this.watched = false,
    this.coverAspectRatio = aspectRatio,
    this.showMetadata = true,
    this.exploreBlur = true,
    this.smartFill = false,
  });

  final bool autofocus;
  final Drama drama;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? subtitle;
  final String? sourceLabel;
  final int? rank;
  final bool watched;
  final double coverAspectRatio;
  final bool showMetadata;
  final bool exploreBlur;
  final bool smartFill;

  static const aspectRatio = 3 / 4.2;

  static double extentFor(
    BuildContext context,
    double width, {
    double coverAspectRatio = aspectRatio,
    bool showMetadata = true,
  }) {
    final design = AppDesign.of(context);
    return (width / coverAspectRatio +
            CineSpace.spaceXS +
            2 * CinePosterTextLine.heightOf(context, design.cardTitle) +
            (showMetadata
                ? CineSpace.spaceXXS +
                      CinePosterTextLine.heightOf(context, design.meta)
                : 0))
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final meta = (subtitle ?? drama.category).trim();
    Widget metaLine(String label) =>
        CinePosterTextLine(text: label, style: design.meta);
    return CinePressable(
      autofocus: autofocus,
      onTap: onTap,
      onLongPress: onLongPress,
      hoverColor: Colors.transparent,
      semanticHint: onLongPress == null ? null : tr('长按或右键查看更多操作'),
      borderRadius: _posterRadius,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: coverAspectRatio,
            child: _PosterArtwork(
              drama: drama,
              rank: rank,
              caption: _episodeCaption(drama),
              sourceLabel: sourceLabel,
              watched: watched,
              exploreBlur: exploreBlur,
              smartFill: smartFill,
              borderRadius: _posterRadius,
            ),
          ),
          const SizedBox(height: CineSpace.spaceXS),
          CinePosterTextLine(
            text: drama.title,
            style: tabular(design.cardTitle),
            lines: 2,
          ),
          if (showMetadata) ...[
            const SizedBox(height: CineSpace.spaceXXS),
            TranslatedText(
              drama.title,
              placeholder: metaLine(meta),
              builder: (translation) => metaLine(
                [translation, if (meta.isNotEmpty) meta].join(' · '),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class CineAvatarTile extends StatelessWidget {
  const CineAvatarTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.onLongPress,
    this.autofocus = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool autofocus;
  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return FocusRing(
      radius: CineRadius.radiusCard,
      child: CinePressable(
        onTap: onTap,
        onLongPress: onLongPress,
        autofocus: autofocus,
        semanticLabel: [
          drama.title,
          if (drama.remark.isNotEmpty) drama.remark,
        ].join(' · '),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: CinePosterFrame(
                borderRadius: BorderRadius.circular(999),
                child: DramaCover(
                  drama: drama,
                  radius: 999,
                  details: false,
                  exploreBlur: true,
                ),
              ),
            ),
            const SizedBox(height: CineSpace.spaceXS),
            CinePosterTextLine(
              text: drama.title,
              style: design.cardTitle,
              lines: 2,
              textAlign: TextAlign.center,
            ),
            if (drama.remark.isNotEmpty) ...[
              const SizedBox(height: CineSpace.spaceXXS),
              CinePosterTextLine(
                text: drama.remark,
                style: design.meta,
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class CinePosterTextLine extends StatelessWidget {
  const CinePosterTextLine({
    super.key,
    required this.text,
    required this.style,
    this.lines = 1,
    this.textAlign,
  });

  final String text;
  final TextStyle style;
  final int lines;
  final TextAlign? textAlign;

  static double heightOf(BuildContext context, TextStyle style) =>
      (MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!)
          .ceilToDouble();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: heightOf(context, style) * lines,
    child: Text(
      text,
      style: style,
      maxLines: lines,
      textAlign: textAlign,
      overflow: TextOverflow.ellipsis,
    ),
  );
}

class CineMagazineCard extends StatelessWidget {
  const CineMagazineCard({
    super.key,
    required this.drama,
    required this.onTap,
    this.onLongPress,
    this.onToggleFollow,
    this.following = false,
    this.watched = false,
    this.sourceLabel,
    this.rank,
    this.eyebrow,
    this.footerAction,
    this.exploreBlur = true,
  });

  final Drama drama;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleFollow;
  final bool following;
  final bool watched;
  final String? sourceLabel;
  final int? rank;
  final String? eyebrow;
  final Widget? footerAction;
  final bool exploreBlur;

  @override
  Widget build(BuildContext context) => CineGroupedCard(
    padding: EdgeInsets.zero,
    borderRadius: _magazineRadius,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CinePressable(
          onTap: onTap,
          onLongPress: onLongPress,
          semanticHint: onLongPress == null ? null : tr('长按或右键查看更多操作'),
          borderRadius: _magazineRadius,
          child: CoverAspectBuilder(
            drama: drama,
            builder: (context, ratio) => LayoutBuilder(
              builder: (context, constraints) =>
                  _body(context, constraints.maxWidth, ratio),
            ),
          ),
        ),
        _footer(context),
        if (footerAction case final action?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: action,
            ),
          ),
      ],
    ),
  );

  Widget _body(BuildContext context, double width, double ratio) {
    final portrait =
        CoverAspectCache.classify(ratio) == CoverOrientation.portrait;
    final effectiveWidth = width.isFinite
        ? width
        : MediaQuery.sizeOf(context).width;
    final inline =
        portrait &&
        effectiveWidth >= 300 &&
        MediaQuery.textScalerOf(context).scale(14) < 24;
    final coverAspectRatio = ratio.clamp(0.58, 2.1);
    final cover = AspectRatio(
      aspectRatio: coverAspectRatio,
      child: _PosterArtwork(
        drama: drama,
        rank: rank,
        watched: watched,
        exploreBlur: exploreBlur,
        smartFill: ratio != coverAspectRatio,
        borderRadius: portrait ? _posterRadius : BorderRadius.zero,
      ),
    );
    final info = _info(context);
    if (inline) {
      return Padding(
        padding: const EdgeInsets.all(CineSpace.spaceSM),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CineSpace.spaceMD,
          children: [
            SizedBox(width: math.min(effectiveWidth * 0.38, 200), child: cover),
            Expanded(child: info),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (portrait)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              CineSpace.spaceSM,
              CineSpace.spaceSM,
              CineSpace.spaceSM,
              0,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: cover,
              ),
            ),
          )
        else
          cover,
        Padding(padding: const EdgeInsets.all(CineSpace.spaceSM), child: info),
      ],
    );
  }

  Widget _info(BuildContext context) {
    final design = AppDesign.of(context);
    final description =
        (drama.remark.isNotEmpty ? drama.remark : drama.description).trim();
    final source = sourceLabel?.trim() ?? '';
    final category = drama.category.trim();
    final tags = drama.tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty && tag != category)
        .toSet()
        .take(3);
    final badges = [
      if (drama.score.isNotEmpty)
        CineBadge(
          label: drama.score,
          tone: CineBadgeTone.vip,
          icon: Icons.star_rounded,
          semanticLabel: tr('评分 {0}', [drama.score]),
        ),
      if (category.isNotEmpty)
        CineBadge(label: category, tone: CineBadgeTone.accent),
      if (drama.heat.isNotEmpty)
        CineBadge(
          label: drama.heat,
          icon: Icons.local_fire_department_rounded,
          semanticLabel: tr('热度：{0}', [drama.heat]),
        ),
      for (final tag in tags) CineBadge(label: tag),
      if (source.isNotEmpty)
        CineBadge(
          label: source,
          tone: CineBadgeTone.source,
          semanticLabel: tr('站源：{0}', [source]),
        ),
    ];
    final synopsis = design.body.copyWith(color: design.textSecondary);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CineSpace.spaceXS,
      children: [
        if (eyebrow case final label?)
          CineBadge(
            label: label,
            tone: CineBadgeTone.accent,
            icon: Icons.auto_awesome_rounded,
          ),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              drama.title,
              style: tabular(design.sectionTitle),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            TranslatedText(drama.title, style: design.meta, maxLines: 1),
          ],
        ),
        if (badges.isNotEmpty)
          Wrap(
            spacing: CineSpace.spaceXXS,
            runSpacing: CineSpace.spaceXXS,
            children: badges,
          ),
        if (description.isNotEmpty)
          TranslatedText(
            description,
            style: synopsis,
            maxLines: 2,
            placeholder: Text(
              description,
              style: synopsis,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  Widget _footer(BuildContext context) {
    final design = AppDesign.of(context);
    final caption = _episodeCaption(drama, preferBadge: false);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        CineSpace.spaceSM,
        0,
        CineSpace.spaceXS,
        CineSpace.spaceXS,
      ),
      child: Row(
        spacing: CineSpace.spaceXS,
        children: [
          Expanded(
            child: Text(
              caption.isEmpty ? tr('集数未知') : caption,
              style: design.meta,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onToggleFollow != null) _followButton(context),
        ],
      ),
    );
  }

  Widget _followButton(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusPill));
    return Tooltip(
      message: following ? tr('取消追剧') : tr('追剧'),
      excludeFromSemantics: true,
      child: CinePressable(
        onTap: onToggleFollow,
        borderRadius: radius,
        selected: following,
        haptic: CineHaptic.selection,
        semanticLabel: following
            ? tr('取消追剧「{0}」', [drama.title])
            : tr('追剧「{0}」', [drama.title]),
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: following ? colors.primaryContainer : design.surfaceElevated,
            borderRadius: radius,
          ),
          child: Icon(
            following ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
            color: following ? colors.onPrimaryContainer : design.textPrimary,
            size: CineIconSize.regular,
          ),
        ),
      ),
    );
  }
}

class _PosterArtwork extends StatelessWidget {
  const _PosterArtwork({
    required this.drama,
    required this.rank,
    required this.exploreBlur,
    required this.smartFill,
    required this.borderRadius,
    this.caption = '',
    this.sourceLabel,
    this.watched = false,
  });

  final Drama drama;
  final int? rank;
  final bool exploreBlur;
  final bool smartFill;
  final BorderRadius borderRadius;
  final String caption;
  final String? sourceLabel;
  final bool watched;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return CinePosterFrame(
      borderRadius: borderRadius,
      child: Stack(
        fit: StackFit.expand,
        children: [
          DramaCover(
            drama: drama,
            radius: 0,
            details: false,
            exploreBlur: exploreBlur,
            measureAspect: true,
            smartFill: smartFill,
            adaptiveDecode: true,
          ),
          if (rank != null || drama.vip || watched || sourceLabel != null)
            PositionedDirectional(
              top: CineSpace.spaceXS,
              bottom: caption.isEmpty
                  ? CineSpace.spaceXS
                  : CinePosterTextLine.heightOf(context, design.meta) +
                        CineSpace.spaceMD,
              start: CineSpace.spaceXS,
              end: CineSpace.spaceXS,
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (context, box) => FittedBox(
                    alignment: AlignmentDirectional.topStart,
                    fit: BoxFit.scaleDown,
                    child: SizedBox(
                      width: box.maxWidth,
                      child: Wrap(
                        spacing: CineSpace.spaceXXS,
                        runSpacing: CineSpace.spaceXXS,
                        children: [
                          if (rank case final rank?)
                            CineBadge(
                              label: '$rank',
                              semanticLabel: tr('第{0}名', [rank]),
                              tone: switch (rank) {
                                1 => CineBadgeTone.rankGold,
                                2 => CineBadgeTone.rankSilver,
                                3 => CineBadgeTone.rankBronze,
                                _ => CineBadgeTone.overlay,
                              },
                            ),
                          if (drama.vip)
                            CineBadge(
                              label: 'VIP',
                              tone: CineBadgeTone.vip,
                              semanticLabel: tr('VIP 内容'),
                            ),
                          if (watched)
                            CineBadge(
                              label: tr('已看过'),
                              tone: CineBadgeTone.overlay,
                              icon: Icons.check_rounded,
                            ),
                          if (sourceLabel case final label?)
                            CineBadge(
                              label: label,
                              tone: CineBadgeTone.overlay,
                              semanticLabel: tr('站源：{0}', [label]),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (caption.isNotEmpty)
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, .38, .72, 1],
                      colors: [
                        Colors.transparent,
                        const Color(0x26000000),
                        design.scrimTop,
                        design.scrimBottom,
                      ],
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      CineSpace.spaceXS,
                      CineSpace.spaceXXXL,
                      CineSpace.spaceXS,
                      CineSpace.spaceXS,
                    ),
                    child: Text(
                      caption,
                      style: design.meta.copyWith(
                        color: Colors.white,
                        shadows: const [
                          Shadow(color: Colors.black54, blurRadius: 4),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class CineShimmerScope extends StatefulWidget {
  const CineShimmerScope({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  static _CineShimmerScopeData? _maybeScopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CineShimmerScopeData>();

  @override
  State<CineShimmerScope> createState() => _CineShimmerScopeState();
}

class _CineShimmerScopeState extends State<CineShimmerScope>
    with SingleTickerProviderStateMixin {
  AnimationController? _animation;

  void _updateMotion() {
    final animate =
        widget.animate &&
        !Motion.reduced(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!animate) {
      _animation?.stop();
      return;
    }
    final animation = _animation ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1700),
    );
    if (!animation.isAnimating) animation.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didUpdateWidget(covariant CineShimmerScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateMotion();
  }

  @override
  void dispose() {
    _animation?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CineShimmerScopeData(
    animation: _animation,
    active:
        widget.animate &&
        !Motion.reduced(context) &&
        TickerMode.valuesOf(context).enabled &&
        _animation != null,
    child: widget.child,
  );
}

class _CineShimmerScopeData extends InheritedWidget {
  const _CineShimmerScopeData({
    required this.animation,
    required this.active,
    required super.child,
  });

  final Animation<double>? animation;
  final bool active;

  @override
  bool updateShouldNotify(_CineShimmerScopeData oldWidget) =>
      animation != oldWidget.animation || active != oldWidget.active;
}

class CineShimmer extends StatefulWidget {
  const CineShimmer({
    super.key,
    required this.child,
    this.animate = true,
    this.semanticLabel,
  });

  final Widget child;
  final bool animate;
  final String? semanticLabel;

  @override
  State<CineShimmer> createState() => _CineShimmerState();
}

class _CineShimmerState extends State<CineShimmer>
    with SingleTickerProviderStateMixin {
  AnimationController? _animation;

  void _updateMotion() {
    if (CineShimmerScope._maybeScopeOf(context) != null) {
      _animation?.stop();
      return;
    }
    final animate =
        widget.animate &&
        !Motion.reduced(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!animate) {
      _animation?.stop();
      return;
    }
    final animation = _animation ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1700),
    );
    if (!animation.isAnimating) animation.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didUpdateWidget(covariant CineShimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateMotion();
  }

  @override
  void dispose() {
    _animation?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final scope = CineShimmerScope._maybeScopeOf(context);
    final animation = scope == null
        ? (widget.animate ? _animation : null)
        : (widget.animate && scope.active ? scope.animation : null);
    final child = animation != null && animation.isAnimating
        ? RepaintBoundary(
            child: AnimatedBuilder(
              animation: animation,
              child: widget.child,
              builder: (context, child) {
                final x =
                    (rtl ? 1 - animation.value : animation.value) * 5 - 2.5;
                return ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment(x - 0.78, -0.3),
                    end: Alignment(x + 0.78, 0.3),
                    colors: [
                      design.shimmerBase,
                      design.shimmerHighlight,
                      design.shimmerBase,
                    ],
                  ).createShader(rect),
                  child: child,
                );
              },
            ),
          )
        : widget.child;
    final label = widget.semanticLabel;
    return label == null
        ? ExcludeSemantics(child: child)
        : Semantics(
            container: true,
            liveRegion: true,
            label: label,
            excludeSemantics: true,
            child: child,
          );
  }
}

class CinePosterSkeleton extends StatelessWidget {
  const CinePosterSkeleton({
    super.key,
    this.coverAspectRatio = CinePosterTile.aspectRatio,
    this.showMetadata = true,
    this.animate = true,
    this.announceLoading = false,
  });

  final double coverAspectRatio;
  final bool showMetadata;
  final bool animate;
  final bool announceLoading;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final titleLine = CinePosterTextLine.heightOf(context, design.cardTitle);
    final metaLine = CinePosterTextLine.heightOf(context, design.meta);
    Widget bar(double width, double height) => FractionallySizedBox(
      widthFactor: width,
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: design.shimmerBase,
            borderRadius: BorderRadius.circular(CineRadius.radiusXS),
          ),
        ),
      ),
    );
    return CineShimmer(
      animate: animate,
      semanticLabel: announceLoading ? tr('正在加载') : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: coverAspectRatio,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: design.shimmerBase,
                borderRadius: _posterRadius,
              ),
            ),
          ),
          const SizedBox(height: CineSpace.spaceXS),
          SizedBox(
            height: titleLine * 2,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                bar(0.9, titleLine * 0.52),
                bar(0.65, titleLine * 0.52),
              ],
            ),
          ),
          if (showMetadata) ...[
            const SizedBox(height: CineSpace.spaceXXS),
            SizedBox(
              height: metaLine,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: bar(0.48, metaLine * 0.48),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
