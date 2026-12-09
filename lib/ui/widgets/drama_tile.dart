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
                        color: Theme.of(context).colorScheme.onSurface
                            .withValues(alpha: layer),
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
      checked: widget.checked,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): ?widget.onMore,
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
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool asCard;
  final BoxFit coverFit;
  final double coverAspectRatio;
  final bool showScore;
  final bool exploreBlur;
  final bool watched;
  final String? subtitle;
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
    smartFill: AppScope.isMobilePhone(context),
    details: !asCard,
    rank: rank,
    showScore: showScore,
    exploreBlur: exploreBlur,
  );

  String get _label => [
    if (rank != null) tr('第{0}名', [rank]),
    drama.title,
    if (watched) tr('已看过'),
    if (asCard && drama.badge.isNotEmpty)
      drama.badge
    else
      tr('{0}集', [drama.episodes]),
    if (drama.vip) 'VIP',
    if (showScore && drama.score.isNotEmpty) tr('评分{0}', [drama.score]),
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

  Widget _card(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final supportingStyle = subtitleStyle(context);
    final category = subtitle ?? drama.category;
    final metadata = [
      if (category.isNotEmpty) category,
      if (drama.badge.isNotEmpty)
        drama.badge
      else if (drama.episodes > 0)
        tr('共 {0} 集', [drama.episodes]),
    ].join(' · ');
    final score = showScore && drama.score.isNotEmpty
        ? tr('评分{0}', [drama.score])
        : null;
    Widget title(int lines) => Text(
      drama.title,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
      style: titleStyle(context, watched: watched),
    );
    return Semantics(
      label: _label,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): ?onMore,
        },
        child: Material(
          color: colors.surfaceContainer,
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
              coverAspectRatio: coverAspectRatio,
              cover: _cover(context),
              info: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  TranslatedText(
                    drama.title,
                    placeholder: title(2),
                    builder: (translation) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        title(1),
                        Text(
                          translation,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: supportingStyle,
                        ),
                      ],
                    ),
                  ),
                  if (metadata.isNotEmpty)
                    Text(
                      metadata,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: supportingStyle,
                    ),
                  if (drama.vip || score != null)
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (drama.vip) const VipBadge(),
                        if (score != null)
                          Text(
                            score,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: supportingStyle.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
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

  static const _inset = 10.0;
  static const borderRadius = BorderRadius.all(Radius.circular(14));

  static Size coverSizeFor(double aspectRatio) {
    if (aspectRatio > 1.18) return const Size(144, 90);
    if (aspectRatio >= 0.85) return const Size(104, 104);
    return const Size(92, 138);
  }

  static double minimumExtentFor(double aspectRatio) =>
      _inset * 2 + coverSizeFor(aspectRatio).height;

  @override
  Widget build(BuildContext context) {
    final size = coverSizeFor(coverAspectRatio);
    return Padding(
      padding: const EdgeInsets.all(_inset),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: 12,
        children: [
          SizedBox(width: size.width, height: size.height, child: cover),
          Expanded(child: info),
        ],
      ),
    );
  }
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
