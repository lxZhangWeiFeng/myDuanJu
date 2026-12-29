import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_scope.dart';
import 'app_breakpoints.dart';

export 'app_breakpoints.dart';

enum GlassTier { fullFrost, tintedGlass, accessibleSolid }

enum GlassStyle { liquid, frosted }

GlassStyle resolveGlassStyle(String glassEffectMode) =>
    switch (glassEffectMode) {
      'frosted' => GlassStyle.frosted,
      'auto'
          when defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.linux =>
        GlassStyle.frosted,
      _ => GlassStyle.liquid,
    };

GlassTier resolveGlassTier({
  bool television = false,
  bool highContrast = false,
  String glassEffectMode = 'auto',
  bool compatibleRendering = false,
  bool lowPower = false,
  bool pureBlack = false,
}) {
  if (television || highContrast || glassEffectMode == 'off') {
    return GlassTier.accessibleSolid;
  }
  if (compatibleRendering) return GlassTier.tintedGlass;
  if (glassEffectMode == 'on' || glassEffectMode == 'frosted') {
    return GlassTier.fullFrost;
  }
  return lowPower || pureBlack ? GlassTier.tintedGlass : GlassTier.fullFrost;
}

abstract final class AppLayoutWidth {
  static const compactDialog = 480.0;
  static const dialog = 560.0;
  static const readable = 720.0;
  static const settings = 760.0;
  static const wideContent = 960.0;
  static const wideGrid = 1440.0;
}

abstract final class CineIconSize {
  static const xs = 14.0;
  static const sm = 16.0;
  static const md = 18.0;
  static const regular = 20.0;
  static const lg = 24.0;
}

abstract final class CineShadow {
  static BoxShadow card(Brightness brightness) => BoxShadow(
    color: brightness == Brightness.dark
        ? const Color(0x40000000)
        : const Color(0x26000000),
    blurRadius: 18,
    spreadRadius: -4,
    offset: const Offset(0, 6),
  );

  static BoxShadow floating(Brightness brightness) => BoxShadow(
    color: brightness == Brightness.dark
        ? const Color(0x73000000)
        : const Color(0x40000000),
    blurRadius: 32,
    offset: const Offset(0, 12),
  );

  static BoxShadow poster(Brightness brightness) => BoxShadow(
    color: brightness == Brightness.dark
        ? const Color(0x59000000)
        : const Color(0x40000000),
    blurRadius: 22,
    offset: const Offset(0, 8),
  );
}

abstract final class CineSpace {
  static const spaceXXS = 4.0;
  static const spaceXS = 8.0;
  static const spaceSM = 12.0;
  static const spaceMD = 16.0;
  static const spaceLG = 20.0;
  static const spaceXL = 24.0;
  static const spaceXXL = 32.0;
  static const spaceXXXL = 48.0;
}

abstract final class CineRadius {
  static const radiusXS = 6.0;
  static const radiusBadge = 8.0;
  static const radiusSM = 10.0;
  static const radiusControl = 12.0;
  static const radiusMD = 14.0;
  static const radiusCard = 16.0;
  static const radiusLG = 18.0;
  static const radiusPanel = 20.0;
  static const radiusXL = 24.0;
  static const radiusPill = 999.0;
}

class AppDesignExtension extends ThemeExtension<AppDesignExtension> {
  const AppDesignExtension({
    required this.glassTier,
    required this.glassStyle,
    required this.canvas,
    required this.surfaceCard,
    required this.surfaceElevated,
    required this.glassFill,
    required this.glassFillStrong,
    required this.glassRimTop,
    required this.glassRimBottom,
    required this.playerGlassFill,
    required this.playerGlassRim,
    this.playerErrorSurface = const Color(0xE6322424),
    this.playerPanelSurface = const Color(0xE0141414),
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.vipGold,
    required this.updateGreen,
    required this.danger,
    required this.scrimTop,
    required this.scrimBottom,
    required this.shimmerBase,
    required this.shimmerHighlight,
    required this.rankGold,
    required this.rankSilver,
    required this.rankBronze,
  });

  factory AppDesignExtension.forBrightness(
    Brightness brightness, {
    bool pureBlack = false,
    GlassTier glassTier = GlassTier.tintedGlass,
    GlassStyle glassStyle = GlassStyle.liquid,
  }) {
    final dark = brightness == Brightness.dark;
    final oled = dark && pureBlack;
    final frosted = glassStyle == GlassStyle.frosted;
    Color neutral(int light, int cinema, int black) => Color(
      oled
          ? black
          : dark
          ? cinema
          : light,
    );
    return AppDesignExtension(
      glassTier: glassTier,
      glassStyle: glassStyle,
      canvas: neutral(0xFFF4F6FA, 0xFF0B0D12, 0xFF000000),
      surfaceCard: neutral(0xFFFFFFFF, 0xFF141821, 0xFF0C0E12),
      surfaceElevated: neutral(0xFFECEFF5, 0xFF1B212E, 0xFF14171E),
      glassFill: frosted
          ? neutral(0xE6FAFBFD, 0xF4171C28, 0xF412151C)
          : neutral(0xDEFFFFFF, 0xF4141926, 0xF4111319),
      glassFillStrong: frosted
          ? neutral(0xF0FAFBFD, 0xFA171C28, 0xFA12151C)
          : neutral(0xF0FFFFFF, 0xFA181D29, 0xFA111319),
      glassRimTop: frosted
          ? neutral(0xCCFFFFFF, 0x28FFFFFF, 0x28FFFFFF)
          : neutral(0xF2FFFFFF, 0x3DFFFFFF, 0x3DFFFFFF),
      glassRimBottom: frosted
          ? neutral(0x160F172A, 0x0AFFFFFF, 0x0AFFFFFF)
          : neutral(0x140F172A, 0x0DFFFFFF, 0x0FFFFFFF),
      playerGlassFill: oled ? const Color(0xD60A0C10) : const Color(0xC710131A),
      playerGlassRim: const Color(0x38FFFFFF),
      textPrimary: neutral(0xFF0F172A, 0xFFF4F6FA, 0xFFF7F8FA),
      textSecondary: neutral(0xFF475569, 0xFF9AA3B5, 0xFF9CA3AF),
      textMuted: neutral(0xFF64748B, 0xFF8B95A7, 0xFF94A3B8),
      vipGold: dark ? const Color(0xFFF59E0B) : const Color(0xFFB45309),
      updateGreen: dark ? const Color(0xFF22C55E) : const Color(0xFF15803D),
      danger: dark ? const Color(0xFFEF4444) : const Color(0xFFDC2626),
      scrimTop: const Color(0x73000000),
      scrimBottom: const Color(0xD1000000),
      shimmerBase: neutral(0xFFE6EAF2, 0xFF1B212E, 0xFF14171E),
      shimmerHighlight: neutral(0xFFF6F8FC, 0xFF2A3343, 0xFF252A35),
      rankGold: const Color(0xFFF4C766),
      rankSilver: const Color(0xFFD0DAE8),
      rankBronze: const Color(0xFFE0A17A),
    );
  }

  final GlassTier glassTier;
  final GlassStyle glassStyle;
  final Color canvas;
  final Color surfaceCard;
  final Color surfaceElevated;
  final Color glassFill;
  final Color glassFillStrong;
  final Color glassRimTop;
  final Color glassRimBottom;
  final Color playerGlassFill;
  final Color playerGlassRim;
  final Color playerErrorSurface;
  final Color playerPanelSurface;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color vipGold;
  final Color updateGreen;
  final Color danger;
  final Color scrimTop;
  final Color scrimBottom;
  final Color shimmerBase;
  final Color shimmerHighlight;
  final Color rankGold;
  final Color rankSilver;
  final Color rankBronze;

  Color get onVipGold => _badgeInk(vipGold);
  Color get onUpdateGreen => _badgeInk(updateGreen);

  static Color _badgeInk(Color fill) =>
      fill.computeLuminance() < .18 ? Colors.white : Colors.black;

  Color get borderDefault => canvas.computeLuminance() > .5
      ? const Color(0xFF778398)
      : const Color(0xFF778195);

  Color get hairline => glassTier == GlassTier.accessibleSolid
      ? textSecondary
      : textPrimary.withValues(alpha: 0.12);

  TextStyle get displayTitle => const TextStyle(
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 1.2,
    letterSpacing: -0.3,
  ).copyWith(color: textPrimary);

  TextStyle get pageTitle => const TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w700,
    height: 1.25,
    letterSpacing: -0.2,
  ).copyWith(color: textPrimary);

  TextStyle get sectionTitle => const TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w700,
    height: 1.3,
    letterSpacing: -0.1,
  ).copyWith(color: textPrimary);

  TextStyle get cardTitle => const TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.35,
    letterSpacing: 0,
  ).copyWith(color: textPrimary);

  TextStyle get body => const TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 1.55,
    letterSpacing: 0,
  ).copyWith(color: textPrimary);

  TextStyle get meta => const TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.35,
    letterSpacing: 0,
    fontFeatures: [FontFeature.tabularFigures()],
  ).copyWith(color: textSecondary);

  TextStyle get micro => const TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.2,
    letterSpacing: 0.2,
    fontFeatures: [FontFeature.tabularFigures()],
  ).copyWith(color: textMuted);

  @override
  AppDesignExtension copyWith({
    GlassTier? glassTier,
    GlassStyle? glassStyle,
    Color? canvas,
    Color? surfaceCard,
    Color? surfaceElevated,
    Color? glassFill,
    Color? glassFillStrong,
    Color? glassRimTop,
    Color? glassRimBottom,
    Color? playerGlassFill,
    Color? playerGlassRim,
    Color? playerErrorSurface,
    Color? playerPanelSurface,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? vipGold,
    Color? updateGreen,
    Color? danger,
    Color? scrimTop,
    Color? scrimBottom,
    Color? shimmerBase,
    Color? shimmerHighlight,
    Color? rankGold,
    Color? rankSilver,
    Color? rankBronze,
  }) => AppDesignExtension(
    glassTier: glassTier ?? this.glassTier,
    glassStyle: glassStyle ?? this.glassStyle,
    canvas: canvas ?? this.canvas,
    surfaceCard: surfaceCard ?? this.surfaceCard,
    surfaceElevated: surfaceElevated ?? this.surfaceElevated,
    glassFill: glassFill ?? this.glassFill,
    glassFillStrong: glassFillStrong ?? this.glassFillStrong,
    glassRimTop: glassRimTop ?? this.glassRimTop,
    glassRimBottom: glassRimBottom ?? this.glassRimBottom,
    playerGlassFill: playerGlassFill ?? this.playerGlassFill,
    playerGlassRim: playerGlassRim ?? this.playerGlassRim,
    playerErrorSurface: playerErrorSurface ?? this.playerErrorSurface,
    playerPanelSurface: playerPanelSurface ?? this.playerPanelSurface,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    textMuted: textMuted ?? this.textMuted,
    vipGold: vipGold ?? this.vipGold,
    updateGreen: updateGreen ?? this.updateGreen,
    danger: danger ?? this.danger,
    scrimTop: scrimTop ?? this.scrimTop,
    scrimBottom: scrimBottom ?? this.scrimBottom,
    shimmerBase: shimmerBase ?? this.shimmerBase,
    shimmerHighlight: shimmerHighlight ?? this.shimmerHighlight,
    rankGold: rankGold ?? this.rankGold,
    rankSilver: rankSilver ?? this.rankSilver,
    rankBronze: rankBronze ?? this.rankBronze,
  );

  @override
  AppDesignExtension lerp(covariant AppDesignExtension? other, double t) {
    if (other == null || identical(this, other)) return this;
    Color blend(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppDesignExtension(
      glassTier: t < 0.5 ? glassTier : other.glassTier,
      glassStyle: t < 0.5 ? glassStyle : other.glassStyle,
      canvas: blend(canvas, other.canvas),
      surfaceCard: blend(surfaceCard, other.surfaceCard),
      surfaceElevated: blend(surfaceElevated, other.surfaceElevated),
      glassFill: blend(glassFill, other.glassFill),
      glassFillStrong: blend(glassFillStrong, other.glassFillStrong),
      glassRimTop: blend(glassRimTop, other.glassRimTop),
      glassRimBottom: blend(glassRimBottom, other.glassRimBottom),
      playerGlassFill: blend(playerGlassFill, other.playerGlassFill),
      playerGlassRim: blend(playerGlassRim, other.playerGlassRim),
      playerErrorSurface: blend(playerErrorSurface, other.playerErrorSurface),
      playerPanelSurface: blend(playerPanelSurface, other.playerPanelSurface),
      textPrimary: blend(textPrimary, other.textPrimary),
      textSecondary: blend(textSecondary, other.textSecondary),
      textMuted: blend(textMuted, other.textMuted),
      vipGold: blend(vipGold, other.vipGold),
      updateGreen: blend(updateGreen, other.updateGreen),
      danger: blend(danger, other.danger),
      scrimTop: blend(scrimTop, other.scrimTop),
      scrimBottom: blend(scrimBottom, other.scrimBottom),
      shimmerBase: blend(shimmerBase, other.shimmerBase),
      shimmerHighlight: blend(shimmerHighlight, other.shimmerHighlight),
      rankGold: blend(rankGold, other.rankGold),
      rankSilver: blend(rankSilver, other.rankSilver),
      rankBronze: blend(rankBronze, other.rankBronze),
    );
  }
}

TextStyle tabular(TextStyle? style) {
  const figures = FontFeature.tabularFigures();
  final features = style?.fontFeatures;
  if (features?.contains(figures) ?? false) return style!;
  return (style ?? const TextStyle()).copyWith(
    fontFeatures: [...?features, figures],
  );
}

bool useCineUi(BuildContext context) =>
    !(AppScope.maybeOf(context)?.television ?? false);

bool isAndroidUi(BuildContext context) =>
    defaultTargetPlatform == TargetPlatform.android && useCineUi(context);

bool isAndroidPhoneUi(BuildContext context) =>
    isAndroidUi(context) && AppScope.formFactorOf(context) == FormFactor.phone;

bool isAndroidPadUi(BuildContext context) =>
    isAndroidUi(context) && AppScope.formFactorOf(context) == FormFactor.pad;

bool isCineMobileUi(BuildContext context) =>
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) &&
    useCineUi(context) &&
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone || FormFactor.pad => true,
      _ => false,
    };

bool isCinePadLayout(BuildContext context, {double? width}) =>
    AppScope.formFactorOf(context) == FormFactor.pad &&
    !AppBreakpoints.isCompact(width ?? AppBreakpoints.of(context));

double cinePageInset(BuildContext context) =>
    isCinePadLayout(context) ? CineSpace.spaceLG : CineSpace.spaceMD;

typedef AndroidDesignExtension = AppDesignExtension;
typedef AndroidDesign = AppDesign;

abstract final class AppDesign {
  static AppDesignExtension of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppDesignExtension>() ??
        AppDesignExtension.forBrightness(
          theme.brightness,
          pureBlack: theme.colorScheme.surface == Colors.black,
          glassTier: !useCineUi(context) || MediaQuery.highContrastOf(context)
              ? GlassTier.accessibleSolid
              : GlassTier.tintedGlass,
        );
  }
}

abstract final class CineDockSizes {
  static const navHeight = 56.0;
  static const playerHeight = 52.0;
  static const bottomGap = 8.0;
  static const betweenGap = 6.0;

  static double playerHeightOf(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return (scaler.scale(14) * 1.35 + scaler.scale(12) * 1.35 + 8).clamp(
      playerHeight,
      double.infinity,
    );
  }

  static double occupiedHeight(
    BuildContext context, {
    required bool hasNavDock,
    required bool hasDockedBar,
  }) =>
      (hasNavDock || hasDockedBar ? bottomGap : 0) +
      (hasNavDock ? navHeight : 0) +
      (hasDockedBar ? playerHeightOf(context) : 0) +
      (hasNavDock && hasDockedBar ? betweenGap : 0);
}

double bottomDockClearance(
  BuildContext context, {
  required bool hasDockedBar,
  bool hasNavDock = true,
}) =>
    (MediaQuery.maybePaddingOf(context)?.bottom ?? 0) +
    CineSpace.spaceMD +
    CineDockSizes.occupiedHeight(
      context,
      hasNavDock: hasNavDock,
      hasDockedBar: hasDockedBar,
    );
