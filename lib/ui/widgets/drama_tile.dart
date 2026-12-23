import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'cover_image.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';
import 'translated_text.dart';

const _coverRadius = 12.0;
const phoneTwoColumnSpacing = 12.0;

class _PosterButton extends StatefulWidget {
  const _PosterButton({
    required this.cover,
    required this.caption,
    required this.label,
    required this.onTap,
    this.coverAspectRatio = 2 / 3,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.checked,
  });
  final Widget cover;
  final List<Widget> caption;
  final String label;
  final VoidCallback onTap;
  final double coverAspectRatio;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? checked;

  @override
  State<_PosterButton> createState() => _PosterButtonState();
}

class _PosterButtonState extends State<_PosterButton> {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;

  void _triggerMore() {
    final onMore = widget.onMore;
    if (onMore == null) return;
    HapticFeedback.mediumImpact();
    onMore();
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final visible = focusVisible(_focused);
    final layer = _pressed ? 0.08 : (_hovered ? 0.06 : 0.0);
    final scale = television ? (visible ? 1.06 : 1.0) : (_pressed ? 0.97 : 1.0);
    final button = InkWell(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onTap: widget.onTap,
      onLongPress: widget.onMore == null ? null : _triggerMore,
      onSecondaryTap: widget.onMore,
      onFocusChange: (focused) => setState(() => _focused = focused),
      onHover: (hovered) => setState(() => _hovered = hovered),
      onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: widget.coverAspectRatio,
            child: FocusOutline(
              visible: visible,
              radius: _coverRadius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.cover,
                  IgnorePointer(
                    child: AnimatedContainer(
                      duration: Motion.of(
                        context,
                        const Duration(milliseconds: 120),
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(_coverRadius),
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: layer),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ...widget.caption,
        ],
      ),
    );
    return Semantics(
      label: widget.label,
      hint: widget.onMore == null ? null : tr('长按或右键查看更多操作'),
      checked: widget.checked,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): ?widget.onMore,
          const SingleActivator(LogicalKeyboardKey.f10, shift: true):
              ?widget.onMore,
        },
        child: AnimatedScale(
          scale: scale,
          duration: Motion.of(context, const Duration(milliseconds: 110)),
          curve: Curves.easeOutCubic,
          child: button,
        ),
      ),
    );
  }
}

Widget _line(BuildContext context, String text, TextStyle style, int lines) =>
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height:
            MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            style.height! *
            lines,
        child: Text(
          text,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );

class DramaTile extends StatelessWidget {
  const DramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.subtitle,
    this.sourceTag,
    this.rank,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.watched = false,
    this.asCard = false,
    this.coverFit = BoxFit.cover,
    this.coverAspectRatio = 2 / 3,
    this.measureCoverAspect = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool asCard;
  final BoxFit coverFit;
  final double coverAspectRatio;
  final bool measureCoverAspect;
  final bool showScore;
  final bool exploreBlur;
  final bool watched;
  final String? subtitle;
  final String? sourceTag;
  final int? rank;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;

  static TextStyle titleStyle(BuildContext context, {bool watched = false}) =>
      TextStyle(
        fontSize: AppScope.of(context).television ? 15 : 14,
        fontWeight: watched ? FontWeight.w400 : FontWeight.w600,
        height: 1.3,
        color: watched ? Theme.of(context).colorScheme.onSurfaceVariant : null,
      );

  static TextStyle subtitleStyle(BuildContext context) => TextStyle(
    fontSize: AppScope.of(context).television ? 13 : 12,
    height: 1.3,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );

  static double extentFor(
    BuildContext context,
    double width, {
    double aspectRatio = 2 / 3,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(titleStyle(context).fontSize!) * 1.3 * 2;
    final subtitle = scaler.scale(subtitleStyle(context).fontSize!) * 1.3;
    return (width / aspectRatio + 9 + title + 4 + subtitle).ceilToDouble();
  }

  Widget _cover(BuildContext context) => DramaCover(
    drama: drama,
    radius: _coverRadius,
    fit: coverFit,
    measureAspect: measureCoverAspect,
    smartFill: AppScope.isMobilePhone(context),
    adaptiveDecode: true,
    rank: rank,
    sourceTag: sourceTag,
    showScore: showScore,
    exploreBlur: exploreBlur,
  );

  String get _label => [
    if (rank != null) tr('第{0}名', [rank]),
    drama.title,
    if (sourceTag case final source?) tr('站源：{0}', [source]),
    if (watched) tr('已看过'),
    if (asCard && drama.badge.isNotEmpty)
      drama.badge
    else
      tr('{0}集', [drama.episodes]),
    if (drama.vip) 'VIP',
    if ((asCard || showScore) && drama.score.isNotEmpty)
      tr('评分{0}', [drama.score]),
  ].join(tr('，'));

  @override
  Widget build(BuildContext context) =>
      asCard ? _card(context) : _poster(context);

  Widget _poster(BuildContext context) => _PosterButton(
    cover: _cover(context),
    coverAspectRatio: coverAspectRatio,
    label: _label,
    onTap: onTap,
    onMore: onMore,
    focusNode: focusNode,
    autofocus: autofocus,
    caption: [
      const SizedBox(height: 9),
      if (subtitle case final subtitle?) ...[
        _line(context, drama.title, titleStyle(context, watched: watched), 2),
        const SizedBox(height: 4),
        _line(context, subtitle, subtitleStyle(context), 1),
      ] else
        TranslatedText(
          drama.title,
          builder: (translation) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                1,
              ),
              const SizedBox(height: 4),
              _line(context, translation, subtitleStyle(context), 2),
            ],
          ),
          placeholder: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                2,
              ),
              const SizedBox(height: 4),
              _line(context, drama.category, subtitleStyle(context), 1),
            ],
          ),
        ),
    ],
  );

  Widget _card(BuildContext context) => CoverAspectBuilder(
    drama: drama,
    builder: (context, ratio) {
      final orientation = CoverAspectCache.classify(ratio);
      final portrait = orientation == CoverOrientation.portrait;
      final square = orientation == CoverOrientation.square;
      return Semantics(
        label: _label,
        hint: onMore == null ? null : tr('长按或右键查看更多操作'),
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): ?onMore,
            const SingleActivator(LogicalKeyboardKey.f10, shift: true): ?onMore,
          },
          child: FocusRing(
            radius: DramaCardLayout.radius,
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainer,
              borderRadius: DramaCardLayout.borderRadius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                focusNode: focusNode,
                autofocus: autofocus,
                onTap: onTap,
                onLongPress: onMore == null
                    ? null
                    : () {
                        HapticFeedback.mediumImpact();
                        onMore!();
                      },
                onSecondaryTap: onMore,
                child: DramaCardLayout(
                  coverAspectRatio: ratio,
                  cover: DramaCover(
                    drama: drama,
                    radius: portrait ? _coverRadius : 0,
                    fit: square ? BoxFit.contain : coverFit,
                    smartFill: square || AppScope.isMobilePhone(context),
                    adaptiveDecode: true,
                    details: false,
                    rank: rank,
                    sourceTag: sourceTag,
                    exploreBlur: exploreBlur,
                  ),
                  info: _cardInfo(context, portrait: portrait),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _cardInfo(BuildContext context, {required bool portrait}) {
    final colors = Theme.of(context).colorScheme;
    final body = TextStyle(
      fontSize: DramaCardLayout.bodySize,
      height: DramaCardLayout.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    final category = subtitle ?? drama.category;
    final metadata = [
      if (category.isNotEmpty) category,
      if (drama.badge.isNotEmpty)
        drama.badge
      else ...[
        if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
        if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
          drama.releaseLabel,
      ],
    ].join(' · ');
    final description = drama.description.trim();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: DramaCardLayout.infoSpacing,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              drama.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: DramaCardLayout.titleSize,
                height: DramaCardLayout.titleHeight,
                fontWeight: watched ? FontWeight.w500 : FontWeight.w700,
                color: watched ? colors.onSurfaceVariant : colors.onSurface,
              ),
            ),
            TranslatedText(
              drama.title,
              builder: (translation) => Padding(
                padding: const EdgeInsets.only(
                  top: DramaCardLayout.infoSpacing,
                ),
                child: Text(
                  translation,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: body,
                ),
              ),
            ),
          ],
        ),
        if (metadata.isNotEmpty || drama.vip || drama.score.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (metadata.isNotEmpty)
                Text(
                  metadata,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: body,
                ),
              if (drama.vip) const VipBadge(),
              if (drama.score.isNotEmpty)
                Text(
                  tr('评分{0}', [drama.score]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: body.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        if (description.isNotEmpty)
          Text(
            description,
            maxLines: portrait ? 4 : 2,
            overflow: TextOverflow.ellipsis,
            style: body,
          )
        else if (portrait && drama.tags.isNotEmpty)
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final tag in drama.tags.take(3))
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: body,
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class DramaCardLayout extends StatelessWidget {
  const DramaCardLayout({
    super.key,
    required this.cover,
    required this.info,
    this.coverAspectRatio = 2 / 3,
  });
  final Widget cover;
  final Widget info;
  final double coverAspectRatio;

  static const radius = 16.0;
  static const borderRadius = BorderRadius.all(Radius.circular(radius));
  static const titleSize = 16.0;
  static const titleHeight = 1.3;
  static const bodySize = 13.0;
  static const bodyHeight = 1.45;
  static const infoSpacing = 4.0;
  static const _inset = 12.0;
  static const _gap = 14.0;
  static const _stackedPadding = EdgeInsets.fromLTRB(14, 12, 14, 14);
  static const _portraitRatio = 2 / 3;

  static double _stackedAspect(double aspectRatio) =>
      aspectRatio > 1.18 ? aspectRatio.clamp(1.45, 1.9) : 4 / 3;

  static double _portraitWidth(double cardWidth) {
    final available = math.max(0.0, cardWidth - 2 * _inset - _gap);
    final preferred = (available * .54).clamp(168.0, 220.0);
    final twoColumnWidth = (cardWidth - phoneTwoColumnSpacing) / 2;
    return math.min(available * .68, math.max(preferred, twoColumnWidth + 12));
  }

  static double _stackedInfoExtent(TextScaler scaler) =>
      2 *
      (scaler.scale(titleSize) * titleHeight +
          scaler.scale(bodySize) * bodyHeight +
          infoSpacing);

  static double minimumExtentFor(
    double aspectRatio, [
    double? width,
    TextScaler scaler = TextScaler.noScaling,
  ]) {
    final cardWidth = width ?? 358.0;
    return aspectRatio < .85
        ? _portraitWidth(cardWidth) / _portraitRatio + 2 * _inset
        : cardWidth / _stackedAspect(aspectRatio) +
              _stackedPadding.vertical +
              _stackedInfoExtent(scaler);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (coverAspectRatio >= .85) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: _stackedAspect(coverAspectRatio),
              child: cover,
            ),
            Padding(
              padding: _stackedPadding,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: _stackedInfoExtent(
                    MediaQuery.textScalerOf(context),
                  ),
                ),
                child: info,
              ),
            ),
          ],
        );
      }
      final width = _portraitWidth(constraints.maxWidth);
      return Padding(
        padding: const EdgeInsets.all(_inset),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: _gap,
          children: [
            SizedBox(
              width: width,
              height: width / _portraitRatio,
              child: cover,
            ),
            Expanded(child: info),
          ],
        ),
      );
    },
  );
}

class ProgressPoster extends StatelessWidget {
  const ProgressPoster({
    super.key,
    required this.drama,
    required this.progress,
    required this.caption,
    required this.onTap,
    this.tag,
    this.onMore,
    this.focusNode,
    this.width = 100,
    this.selected,
    this.badge,
    this.cornerBadge,
    this.smartFill = false,
  });
  final Drama drama;
  final double? progress;
  final String caption;
  final String? tag;
  final String? badge;
  final (String, String)? cornerBadge;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final double width;
  final bool? selected;
  final bool smartFill;

  static double extentFor(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final television = AppScope.of(context).television;
    final title = scaler.scale(television ? 15 : 14) * 1.3;
    final caption = scaler.scale(television ? 13 : 12) * 1.3;
    return (width * 1.5 + 8 + title + 2 + caption).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    return SizedBox(
      width: width,
      child: _PosterButton(
        cover: Stack(
          fit: StackFit.expand,
          children: [
            DramaCover(
              drama: drama,
              radius: _coverRadius,
              details: false,
              smartFill: smartFill,
              adaptiveDecode: true,
            ),
            if (tag case final tag?)
              Positioned(
                left: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    tag,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            if (badge case final badge? when selected == null)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: colors.onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            if (television)
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.all(
                      Radius.circular(_coverRadius),
                    ),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [.55, 1],
                      colors: [Colors.transparent, Color(0xB3000000)],
                    ),
                  ),
                ),
              ),
            if (cornerBadge case (final line1, final line2))
              Positioned(
                right: television ? 8 : 6,
                bottom: progress != null ? (television ? 16 : 8) : 6,
                child: IgnorePointer(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (width - 16).clamp(0.0, double.infinity),
                    ),
                    child: Container(
                      key: const ValueKey('poster-corner-badge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.68),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            line1,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: television ? 11.5 : 10.5,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                            ),
                          ),
                          Text(
                            line2,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.85),
                              fontSize: television ? 10.5 : 9.5,
                              fontWeight: FontWeight.w500,
                              height: 1.25,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (progress case final progress?)
              Positioned(
                left: television ? 8 : _coverRadius,
                right: television ? 8 : _coverRadius,
                bottom: television ? 8 : 0,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(television ? 2 : 1.5),
                  child: LinearProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    minHeight: television ? 4 : 3,
                    color: colors.primaryFixedDim,
                    backgroundColor: Colors.white.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.zero,
                    stopIndicatorColor: Colors.transparent,
                  ),
                ),
              ),
            if (selected case final selected?) ...[
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: selected ? 1 : 0,
                  duration: Motion.of(context, Motion.short),
                  curve: Motion.standard,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(_coverRadius),
                      border: Border.all(color: colors.primary, width: 3),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 8,
                top: 8,
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.short),
                  curve: Motion.standard,
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? colors.primary
                        : Colors.black.withValues(alpha: 0.35),
                    border: selected
                        ? null
                        : Border.all(color: Colors.white, width: 2),
                  ),
                  child: ToggleIconSwitcher(
                    child: selected
                        ? Icon(
                            Icons.check_rounded,
                            key: const ValueKey(true),
                            size: 18,
                            color: colors.onPrimary,
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ],
          ],
        ),
        label: [
          drama.title,
          ?tag,
          ?badge,
          if (cornerBadge case (final line1, final line2)) ...[line1, line2],
          caption,
        ].join(tr('，')),
        checked: selected,
        onTap: onTap,
        onMore: onMore,
        focusNode: focusNode,
        caption: [
          const SizedBox(height: 8),
          _line(
            context,
            drama.title,
            TextStyle(
              fontSize: television ? 15 : 14,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
            1,
          ),
          const SizedBox(height: 2),
          _line(
            context,
            caption,
            TextStyle(
              fontSize: television ? 13 : 12,
              height: 1.3,
              color: colors.onSurfaceVariant,
            ),
            1,
          ),
        ],
      ),
    );
  }
}
