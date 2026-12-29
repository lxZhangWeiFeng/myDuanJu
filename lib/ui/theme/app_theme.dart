import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_design.dart';
import 'motion.dart';

abstract final class AppTheme {
  static List<String> get cjkFontFallback {
    if (Platform.isWindows) {
      return const ['Microsoft YaHei'];
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return const ['PingFang SC', 'Hiragino Sans GB'];
    }
    if (Platform.isLinux) {
      return const [
        'Noto Sans CJK SC',
        'Source Han Sans SC',
        'WenQuanYi Micro Hei',
      ];
    }
    return const ['Noto Sans CJK SC', 'Noto Sans SC'];
  }

  static ThemeMode mode(String preference) => switch (preference) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  static SystemUiOverlayStyle systemBars(Brightness brightness) {
    final icons = brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: icons,
      statusBarBrightness: brightness,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static ThemeData build(
    Color seed,
    Brightness brightness, {
    required bool television,
    bool pureBlack = false,
    GlassTier glassTier = GlassTier.tintedGlass,
    GlassStyle glassStyle = GlassStyle.liquid,
  }) {
    final white = seed == Colors.white;
    var seeded = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: white || seed == Colors.black
          ? DynamicSchemeVariant.monochrome
          : DynamicSchemeVariant.tonalSpot,
    );
    if (white && brightness == Brightness.light) {
      seeded = seeded.copyWith(surface: Colors.white);
    }
    var design = !television
        ? AppDesignExtension.forBrightness(
            brightness,
            pureBlack: pureBlack,
            glassTier: glassTier,
            glassStyle: glassStyle,
          )
        : null;
    if (design != null) {
      final tint = !white && seed != Colors.black;
      design = design.copyWith(
        canvas: white && brightness == Brightness.light
            ? Colors.white
            : tint && !(pureBlack && brightness == Brightness.dark)
            ? Color.lerp(design.canvas, seeded.primary, .025)
            : design.canvas,
        surfaceCard: tint
            ? Color.lerp(design.surfaceCard, seeded.primary, .025)
            : design.surfaceCard,
      );
    }
    final scheme = design != null
        ? seeded.copyWith(
            surface: design.canvas,
            surfaceDim: design.canvas,
            surfaceBright: design.surfaceElevated,
            surfaceContainerLowest: design.canvas,
            surfaceContainerLow: design.surfaceCard,
            surfaceContainer: design.surfaceCard,
            surfaceContainerHigh: design.surfaceElevated,
            surfaceContainerHighest: design.surfaceElevated,
            onSurface: design.textPrimary,
            onSurfaceVariant: design.textSecondary,
            outline: design.borderDefault,
            outlineVariant: design.hairline,
          )
        : pureBlack && brightness == Brightness.dark
        ? seeded.copyWith(
            surface: Colors.black,
            surfaceDim: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xFF0B0B0B),
            surfaceContainer: const Color(0xFF121212),
            surfaceContainerHigh: const Color(0xFF1A1A1A),
            surfaceContainerHighest: const Color(0xFF242424),
          )
        : seeded;
    final theme = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamilyFallback: cjkFontFallback,
      scaffoldBackgroundColor: scheme.surface,
      pageTransitionsTheme: pageTransitions(television: television),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: scheme.surfaceContainerHighest,
        scrolledUnderElevation: 2,
        centerTitle: false,
        systemOverlayStyle: systemBars(brightness),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        dragHandleSize: const Size(36, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(CineRadius.radiusXL),
          ),
        ),
      ),
      snackBarTheme: television
          ? null
          : SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
              elevation: 4,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(CineRadius.radiusControl),
              ),
              insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
    final titled = theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return theme.textTheme.labelMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          );
        }),
      ),
    );
    if (television) return _television(titled);
    return design == null ? titled : _cineGlass(titled, design);
  }

  static ThemeData _cineGlass(ThemeData theme, AppDesignExtension design) {
    final colors = theme.colorScheme;
    const sheetShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(CineRadius.radiusXL),
      ),
    );
    const dialogShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(CineRadius.radiusLG)),
    );
    const buttonStyle = ButtonStyle(
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(CineRadius.radiusSM)),
        ),
      ),
    );
    final outlined = WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled) ||
          states.contains(WidgetState.selected)) {
        return Colors.transparent;
      }
      return colors.outline;
    });
    return theme.copyWith(
      extensions: [design],
      textTheme: theme.textTheme.copyWith(
        headlineSmall: theme.textTheme.headlineSmall?.merge(
          design.displayTitle,
        ),
        titleLarge: theme.textTheme.titleLarge?.merge(design.pageTitle),
        titleMedium: theme.textTheme.titleMedium?.merge(design.sectionTitle),
        titleSmall: theme.textTheme.titleSmall?.merge(design.cardTitle),
        bodyMedium: theme.textTheme.bodyMedium?.merge(design.body),
        bodySmall: theme.textTheme.bodySmall?.merge(design.meta),
        labelSmall: theme.textTheme.labelSmall?.merge(design.micro),
      ),
      appBarTheme: theme.appBarTheme.copyWith(titleTextStyle: design.pageTitle),
      filledButtonTheme: const FilledButtonThemeData(style: buttonStyle),
      elevatedButtonTheme: const ElevatedButtonThemeData(style: buttonStyle),
      outlinedButtonTheme: const OutlinedButtonThemeData(style: buttonStyle),
      textButtonTheme: const TextButtonThemeData(style: buttonStyle),
      bottomSheetTheme: theme.bottomSheetTheme.copyWith(
        backgroundColor: design.surfaceCard,
        dragHandleColor: design.textSecondary,
        shape: sheetShape,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: design.surfaceCard,
        surfaceTintColor: Colors.transparent,
        shape: dialogShape,
        titleTextStyle: design.pageTitle,
        contentTextStyle: design.body,
      ),
      snackBarTheme: theme.snackBarTheme.copyWith(
        backgroundColor: design.textPrimary,
        contentTextStyle: design.body.copyWith(color: design.canvas),
        actionTextColor: colors.inversePrimary,
        closeIconColor: design.canvas,
      ),
      dividerTheme: theme.dividerTheme.copyWith(color: design.hairline),
      switchTheme: SwitchThemeData(
        materialTapTargetSize: MaterialTapTargetSize.padded,
        trackOutlineColor: outlined,
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return design.textPrimary.withValues(alpha: 0.12);
          }
          return states.contains(WidgetState.selected)
              ? colors.primary
              : design.surfaceElevated;
        }),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return design.textPrimary.withValues(alpha: 0.38);
          }
          return states.contains(WidgetState.selected)
              ? colors.onPrimary
              : design.textSecondary;
        }),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colors.primary,
        inactiveTrackColor: colors.outline,
        thumbColor: colors.primary,
        overlayColor: colors.primary.withValues(alpha: 0.12),
        valueIndicatorColor: colors.primary,
        valueIndicatorTextStyle: design.meta.copyWith(color: colors.onPrimary),
      ),
    );
  }

  static ThemeData _television(ThemeData theme) {
    final colors = theme.colorScheme;
    final button = ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.focused)
            ? colors.onSurface.withValues(alpha: 0.12)
            : null,
      ),
      minimumSize: const WidgetStatePropertyAll(Size(52, 48)),
    );
    return theme.copyWith(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      focusColor: colors.primary.withValues(alpha: 0.16),
      iconButtonTheme: IconButtonThemeData(style: button),
      filledButtonTheme: FilledButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button),
      textButtonTheme: TextButtonThemeData(style: button),
    );
  }
}
