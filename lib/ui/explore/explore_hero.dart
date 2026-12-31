import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../components/cine_cards.dart';
import '../components/cine_poster_card.dart';
import '../components/cine_pressable.dart';
import '../cover_blur.dart';
import '../detail/poster_glow.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/focus_ring.dart';
import '../widgets/translated_text.dart';

const _shade = Color(0xFF161214);

typedef _HeroMetrics = ({
  double design,
  double height,
  double radius,
  EdgeInsets padding,
  Size cover,
  double coverRadius,
  double gap,
  double? width,
  double title,
  double meta,
  double button,
  bool detail,
});

_HeroMetrics _scale(_HeroMetrics base, double k) => (
  design: base.design,
  height: base.height * k,
  radius: base.radius * k,
  padding: base.padding * k,
  cover: base.cover * k,
  coverRadius: base.coverRadius * k,
  gap: base.gap * k,
  width: switch (base.width) {
    final width? => width * k,
    null => null,
  },
  title: base.title * k,
  meta: base.meta * k,
  button: base.button * k,
  detail: base.detail,
);

class ExploreHero extends StatelessWidget {
  const ExploreHero({
    super.key,
    required this.drama,
    required this.kicker,
    required this.meta,
    required this.action,
    required this.onPlay,
    required this.onDetail,
    this.progress,
  });
  final Drama drama;
  final String kicker;
  final String meta;
  final String action;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final double? progress;

  _HeroMetrics _metrics(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => (
          design: 358,
          height: 196,
          radius: CineRadius.radiusPanel,
          padding: const EdgeInsets.all(16),
          cover: const Size(109, 164),
          coverRadius: CineRadius.radiusControl,
          gap: 16,
          width: null,
          title: 20,
          meta: 13,
          button: 40,
          detail: false,
        ),
        FormFactor.window => (
          design: 1312,
          height: 232,
          radius: CineRadius.radiusXL,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          cover: const Size(128, 192),
          coverRadius: CineRadius.radiusMD,
          gap: 24,
          width: 520,
          title: 28,
          meta: 14,
          button: 40,
          detail: true,
        ),
        FormFactor.pad => (
          design: 914,
          height: 224,
          radius: CineRadius.radiusXL,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          cover: const Size(123, 184),
          coverRadius: CineRadius.radiusMD,
          gap: 24,
          width: 440,
          title: 26,
          meta: 14,
          button: 44,
          detail: true,
        ),
        FormFactor.television => (
          design: 844,
          height: 196,
          radius: CineRadius.radiusPanel,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          cover: const Size(107, 160),
          coverRadius: CineRadius.radiusControl,
          gap: 22,
          width: 420,
          title: 26,
          meta: 14,
          button: 40,
          detail: true,
        ),
      };

  @override
  Widget build(BuildContext context) => useCineUi(context)
      ? _cinema(context)
      : CoverAspectBuilder(
          drama: drama,
          builder: (context, _) => LayoutBuilder(
            builder: (context, constraints) {
              final base = _metrics(context);
              final k = math.max(
                1.0,
                dramaTileWidth(context, constraints.maxWidth) /
                    dramaTileWidth(context, base.design),
              );
              return _hero(context, _scale(base, k), k, constraints.maxWidth);
            },
          ),
        );

  Widget _cinema(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final blurred =
        CoverBlurScope.of(context)?.blurs(drama, explore: true) ?? false;
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusXL));
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: design.hairline),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: design.surfaceCard,
                child: blurred || design.glassTier == GlassTier.accessibleSolid
                    ? null
                    : PosterGlow(drama: drama, background: design.surfaceCard),
              ),
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final compact =
                    isCompactUi(context) || AppBreakpoints.isCompact(width);
                final stacked =
                    width < 320 ||
                    (compact &&
                        MediaQuery.textScalerOf(context).scale(14) >= 24);
                final inset = compact ? CineSpace.spaceSM : CineSpace.spaceXL;
                final poster = CinePressable(
                  semanticLabel: tr('查看详情'),
                  borderRadius: const BorderRadius.all(
                    Radius.circular(CineRadius.radiusMD),
                  ),
                  onTap: onDetail,
                  child: CoverAspectBuilder(
                    drama: drama,
                    builder: (context, ratio) {
                      final landscape =
                          CoverAspectCache.classify(ratio) ==
                          CoverOrientation.landscape;
                      final available = math.max(0.0, width - inset * 2);
                      final limit = landscape
                          ? (compact ? 146.0 : 240.0)
                          : (compact ? 100.0 : 156.0);
                      return SizedBox(
                        width: math.min(
                          limit,
                          stacked ? available : available * .45,
                        ),
                        child: AspectRatio(
                          aspectRatio: ratio.clamp(2 / 3, 16 / 9),
                          child: CinePosterFrame(
                            child: DramaCover(
                              drama: drama,
                              details: false,
                              adaptiveDecode: true,
                              radius: 0,
                              exploreBlur: true,
                              smartFill: true,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                );
                final details = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CineSpace.spaceXS,
                  children: [
                    CineBadge(label: kicker, tone: CineBadgeTone.accent),
                    Text(
                      drama.title,
                      style: compact ? design.pageTitle : design.displayTitle,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    TranslatedText(
                      drama.title,
                      style: design.meta,
                      maxLines: 2,
                    ),
                    Wrap(
                      spacing: CineSpace.spaceXXS,
                      runSpacing: CineSpace.spaceXXS,
                      children: [
                        CineBadge(
                          label: SourceSite.byId(drama.source).name,
                          tone: CineBadgeTone.source,
                        ),
                        if (drama.category.trim().isNotEmpty)
                          CineBadge(label: drama.category),
                      ],
                    ),
                    if (meta.isNotEmpty) Text(meta, style: design.meta),
                    if (progress case final value?)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 400),
                        child: LinearProgressIndicator(
                          value: value.clamp(0.0, 1.0),
                          borderRadius: BorderRadius.circular(
                            CineRadius.radiusPill,
                          ),
                          backgroundColor: colors.primary.withValues(
                            alpha: .16,
                          ),
                          stopIndicatorColor: Colors.transparent,
                          semanticsLabel: tr('观看进度'),
                        ),
                      ),
                  ],
                );
                final info = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CineSpace.spaceXS,
                  children: [
                    CinePressable(
                      expand: true,
                      semanticLabel: tr('查看详情'),
                      borderRadius: const BorderRadius.all(
                        Radius.circular(CineRadius.radiusMD),
                      ),
                      onTap: onDetail,
                      child: details,
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                      ),
                      onPressed: onPlay,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(action),
                    ),
                  ],
                );
                return Padding(
                  padding: EdgeInsets.all(inset),
                  child: stacked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: inset,
                          children: [poster, info],
                        )
                      : Row(
                          spacing: inset,
                          children: [
                            poster,
                            Expanded(child: info),
                          ],
                        ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _title(
    String title,
    _HeroMetrics metrics,
    int lines, {
    double? size,
  }) => Text(
    title,
    maxLines: lines,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: size ?? metrics.title,
      fontWeight: FontWeight.w800,
      height: 1.3,
      color: Colors.white,
    ),
  );

  Widget _hero(
    BuildContext context,
    _HeroMetrics metrics,
    double k,
    double width,
  ) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final phone = AppScope.isMobilePhone(context);
    final muted = Colors.white.withValues(alpha: 0.78);
    final buttonSize = Size(0, metrics.button);
    final play = FocusRing(
      radius: CineRadius.radiusPill,
      child: FilledButton.icon(
        autofocus: television && ShellForeground.of(context),
        onPressed: onPlay,
        style: FilledButton.styleFrom(
          backgroundColor: colors.primaryFixedDim,
          foregroundColor: colors.onPrimaryFixed,
          minimumSize: buttonSize,
          padding: phone
              ? const EdgeInsets.symmetric(horizontal: 12)
              : EdgeInsets.fromLTRB(14 * k, 0, 20 * k, 0),
          iconSize: 18 * k,
          textStyle: TextStyle(
            fontSize: metrics.meta,
            fontWeight: FontWeight.w700,
          ),
        ),
        icon: const Icon(Icons.play_arrow_rounded),
        label: Text(action),
      ),
    );
    final info = Column(
      mainAxisSize: phone ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6 * k,
      children: [
        Text(
          kicker,
          style: TextStyle(
            fontSize: metrics.meta - 1,
            fontWeight: FontWeight.w500,
            height: 1.3,
            color: muted,
          ),
        ),
        TranslatedText(
          drama.title,
          builder: (translation) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: (television ? 1 : 2) * k,
            children: [
              _title(drama.title, metrics, 1, size: television ? 22 * k : null),
              Text(
                translation,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: metrics.meta,
                  fontWeight: FontWeight.w600,
                  height: television ? 1.2 : 1.3,
                  color: muted,
                ),
              ),
            ],
          ),
          placeholder: _title(drama.title, metrics, metrics.detail ? 1 : 2),
        ),
        Text(
          meta,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: metrics.meta, height: 1.3, color: muted),
        ),
        if (progress case final progress?)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 4,
              color: colors.primaryFixedDim,
              backgroundColor: Colors.white.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(2),
              stopIndicatorColor: Colors.transparent,
            ),
          ),
        if (phone)
          play
        else
          Expanded(
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Row(
                spacing: 12 * k,
                children: [
                  play,
                  if (metrics.detail)
                    FocusRing(
                      radius: CineRadius.radiusPill,
                      child: FilledButton(
                        onPressed: onDetail,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white.withValues(alpha: 0.16),
                          foregroundColor: Colors.white,
                          minimumSize: buttonSize,
                          padding: EdgeInsets.symmetric(horizontal: 20 * k),
                          textStyle: TextStyle(fontSize: metrics.meta),
                        ),
                        child: Text(tr('详情')),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
    final cover = phone
        ? switch (CoverAspectCache.instance.orientationOfDrama(drama)) {
            CoverOrientation.landscape => Size(134 * k, 88 * k),
            CoverOrientation.square => Size(116 * k, 116 * k),
            CoverOrientation.portrait => metrics.cover,
          }
        : metrics.cover;
    final maxCoverWidth =
        math.max(0.0, width - metrics.padding.horizontal) * 0.45;
    final coverSize = phone && cover.width > maxCoverWidth
        ? cover * (maxCoverWidth / cover.width)
        : cover;
    return Semantics(
      container: true,
      label: kicker,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(metrics.radius),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: metrics.height),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              const Positioned.fill(child: ColoredBox(color: _shade)),
              Positioned.fill(
                child: CoverBackdrop(
                  drama: drama,
                  sigma: 40,
                  overlay: LinearGradient(
                    stops: metrics.detail ? const [0, 0.55, 1] : const [0, 1],
                    colors: metrics.detail
                        ? [
                            _shade.withValues(alpha: 0.9),
                            _shade.withValues(alpha: 0.7),
                            _shade.withValues(alpha: 0.2),
                          ]
                        : [
                            _shade.withValues(alpha: 0.88),
                            _shade.withValues(alpha: 0.55),
                          ],
                  ),
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: phone ? onDetail : null,
                  splashColor: Colors.white.withValues(alpha: 0.08),
                  highlightColor: Colors.white.withValues(alpha: 0.05),
                  child: Padding(
                    padding: metrics.padding,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      spacing: metrics.gap,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              metrics.coverRadius,
                            ),
                            boxShadow: [
                              CineShadow.poster(Theme.of(context).brightness),
                            ],
                          ),
                          child: SizedBox.fromSize(
                            size: coverSize,
                            child: DramaCover(
                              drama: drama,
                              radius: metrics.coverRadius,
                              details: false,
                              exploreBlur: true,
                              smartFill: phone,
                              adaptiveDecode: true,
                            ),
                          ),
                        ),
                        if (metrics.width case final width?)
                          Flexible(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: width),
                              child: info,
                            ),
                          )
                        else
                          Expanded(child: info),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
