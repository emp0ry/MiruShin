import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_fonts.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_theme_extension.dart';
import 'app_typography.dart';

abstract final class AppTheme {
  static ThemeData dark({
    Color accent = AppColors.accentPurple,
    Locale? locale,
  }) {
    final AppThemeExtension palette = AppThemeExtension.dark();
    final scheme = _surfaceScheme(
      accent: accent,
      brightness: Brightness.dark,
      background: AppColors.background,
      palette: palette,
    );

    return _base(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.background,
      palette: palette,
      locale: locale,
    );
  }

  static ThemeData light({
    Color accent = AppColors.accentPurple,
    Locale? locale,
  }) {
    final AppThemeExtension palette = AppThemeExtension.light();
    final scheme = _surfaceScheme(
      accent: accent,
      brightness: Brightness.light,
      background: AppColors.lightBackground,
      palette: palette,
    );

    return _base(
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.lightBackground,
      palette: palette,
      locale: locale,
    );
  }

  static ThemeData oled({
    Color accent = AppColors.accentPurple,
    Locale? locale,
  }) {
    final AppThemeExtension palette = AppThemeExtension.oled();
    final scheme = _surfaceScheme(
      accent: accent,
      brightness: Brightness.dark,
      background: Colors.black,
      palette: palette,
    );

    return _base(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: Colors.black,
      palette: palette,
      locale: locale,
    );
  }

  static ColorScheme _surfaceScheme({
    required Color accent,
    required Brightness brightness,
    required Color background,
    required AppThemeExtension palette,
  }) {
    final dark = brightness == Brightness.dark;
    final surface = palette.surfaceColor;
    final raised = palette.surfaceSoftColor;
    final ink = palette.textPrimaryColor;
    final outline = Color.alphaBlend(
      ink.withValues(alpha: dark ? .11 : .14),
      surface,
    );
    final highest = Color.lerp(raised, ink, dark ? .075 : .06)!;
    return ColorScheme.fromSeed(
      seedColor: accent,
      brightness: brightness,
    ).copyWith(
      primary: accent,
      surface: surface,
      surfaceContainerLowest: dark ? background : surface,
      surfaceContainerLow: dark
          ? Color.lerp(background, surface, .64)!
          : Color.lerp(surface, raised, .43)!,
      surfaceContainer: surface,
      surfaceContainerHigh: raised,
      surfaceContainerHighest: highest,
      surfaceDim: dark ? background : raised,
      surfaceBright: dark ? highest : surface,
      surfaceTint: Colors.transparent,
      onSurface: ink,
      onSurfaceVariant: palette.textSecondaryColor,
      outline: palette.textMutedColor,
      outlineVariant: outline,
      inverseSurface: dark ? AppColors.lightBackground : AppColors.surfaceSoft,
      onInverseSurface: dark
          ? AppColors.lightTextPrimary
          : AppColors.textPrimary,
      error: AppColors.danger,
    );
  }

  static ThemeData _base({
    required Brightness brightness,
    required ColorScheme colorScheme,
    required Color scaffoldBackgroundColor,
    required AppThemeExtension palette,
    required Locale? locale,
  }) {
    final bool isDark = brightness == Brightness.dark;
    final faces = AppFonts.forLocale(locale);
    return ThemeData(
      fontFamily: faces.first,
      fontFamilyFallback: faces.sublist(1),
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBackgroundColor,
      visualDensity: VisualDensity.adaptivePlatformDensity,
      textTheme: AppTypography.textTheme(brightness),
      canvasColor: scaffoldBackgroundColor,
      cardColor: palette.glassColor,
      dividerColor: palette.borderColor,
      // Keep press feedback smooth and predictable. InkSparkle renders a
      // particle burst that looks noisy on compact buttons and icon actions.
      splashFactory: InkRipple.splashFactory,
      // Strong, accent-tinted focus highlight so D-pad / keyboard navigation is
      // clearly visible on every ink-based surface (InkWell, ListTile, etc.).
      // This is the backbone of the 10-foot (Android TV) experience and is
      // inert on touch, where widgets never take focus. InkResponse falls back
      // to this color when a widget doesn't set its own focusColor.
      focusColor: colorScheme.primary.withValues(alpha: 0.30),
      extensions: <ThemeExtension<dynamic>>[palette],
      appBarTheme: AppBarTheme(
        elevation: 0,
        centerTitle: false,
        backgroundColor: Colors.transparent,
        foregroundColor: palette.textPrimaryColor,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: palette.glassColor,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.lg),
          side: BorderSide(color: palette.borderColor),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.surfaceColor,
        modalBackgroundColor: palette.surfaceColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.lg),
          ),
          side: BorderSide(color: palette.borderColor),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.xl),
          side: BorderSide(color: palette.borderColor),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        backgroundColor: colorScheme.inverseSurface,
        contentTextStyle: TextStyle(
          color: colorScheme.onInverseSurface,
          fontWeight: FontWeight.w600,
        ),
        actionTextColor: colorScheme.primary,
        insetPadding: const EdgeInsets.all(AppSpacing.lg),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.md),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll<Color>(
            palette.textSecondaryColor,
          ),
          overlayColor: WidgetStateProperty.resolveWith<Color>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.pressed)) {
              return colorScheme.primary.withValues(alpha: 0.22);
            }
            if (states.contains(WidgetState.focused)) {
              return colorScheme.primary.withValues(alpha: 0.30);
            }
            if (states.contains(WidgetState.hovered)) {
              return colorScheme.primary.withValues(alpha: 0.12);
            }
            return Colors.transparent;
          }),
          shape: WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: AppRadius.all(AppRadius.md)),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.glassStrongColor,
        hintStyle: TextStyle(color: palette.textMutedColor),
        prefixIconColor: palette.textSecondaryColor,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.lg,
        ),
        border: OutlineInputBorder(
          borderRadius: AppRadius.all(AppRadius.lg),
          borderSide: BorderSide(color: palette.borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.all(AppRadius.lg),
          borderSide: BorderSide(color: palette.borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.all(AppRadius.lg),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style:
            FilledButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.md,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: AppRadius.all(AppRadius.md),
              ),
              textStyle: TextStyle(
                fontFamily: faces.first,
                fontFamilyFallback: faces.sublist(1),
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              // Brighten the fill on focus so the D-pad selection reads clearly.
              overlayColor: WidgetStateProperty.resolveWith<Color?>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.pressed)) {
                  return colorScheme.onPrimary.withValues(alpha: 0.20);
                }
                if (states.contains(WidgetState.focused)) {
                  return colorScheme.onPrimary.withValues(alpha: 0.26);
                }
                if (states.contains(WidgetState.hovered)) {
                  return colorScheme.onPrimary.withValues(alpha: 0.12);
                }
                return null;
              }),
            ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style:
            OutlinedButton.styleFrom(
              minimumSize: const Size(48, 48),
              foregroundColor: palette.textPrimaryColor,
              side: BorderSide(color: palette.borderColor),
              shape: RoundedRectangleBorder(
                borderRadius: AppRadius.all(AppRadius.md),
              ),
              textStyle: TextStyle(
                fontFamily: faces.first,
                fontFamilyFallback: faces.sublist(1),
                fontWeight: FontWeight.w700,
              ),
            ).copyWith(
              overlayColor: WidgetStateProperty.resolveWith<Color?>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.pressed)) {
                  return colorScheme.primary.withValues(alpha: 0.18);
                }
                if (states.contains(WidgetState.focused)) {
                  return colorScheme.primary.withValues(alpha: 0.22);
                }
                if (states.contains(WidgetState.hovered)) {
                  return colorScheme.primary.withValues(alpha: 0.10);
                }
                return null;
              }),
              // Accent ring around the outline when focused via remote/keyboard.
              side: WidgetStateProperty.resolveWith<BorderSide>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.focused)) {
                  return BorderSide(color: colorScheme.primary, width: 2);
                }
                return BorderSide(color: palette.borderColor);
              }),
            ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: palette.glassStrongColor,
        selectedColor: colorScheme.primary.withValues(alpha: 0.18),
        side: BorderSide(color: palette.borderColor),
        labelStyle: TextStyle(
          color: palette.textSecondaryColor,
          fontWeight: FontWeight.w700,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.md),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        elevation: 0,
        height: 72,
        backgroundColor: palette.glassStrongColor,
        indicatorColor: colorScheme.primary.withValues(alpha: 0.16),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => TextStyle(
            color: states.contains(WidgetState.selected)
                ? colorScheme.primary
                : palette.textMutedColor,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: Colors.transparent,
        indicatorColor: colorScheme.primary.withValues(alpha: 0.16),
        selectedIconTheme: IconThemeData(color: colorScheme.primary),
        unselectedIconTheme: IconThemeData(color: palette.textMutedColor),
        selectedLabelTextStyle: TextStyle(
          color: colorScheme.primary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: palette.textMutedColor,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith(
            (Set<WidgetState> states) => states.contains(WidgetState.selected)
                ? colorScheme.primary
                : palette.textSecondaryColor,
          ),
          side: WidgetStatePropertyAll<BorderSide>(
            BorderSide(color: palette.borderColor),
          ),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colorScheme.primary,
        inactiveTrackColor: palette.surfaceSoftColor,
        thumbColor: colorScheme.primary,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colorScheme.primary,
        linearTrackColor: palette.surfaceSoftColor,
        circularTrackColor: palette.surfaceSoftColor,
      ),
      scrollbarTheme: ScrollbarThemeData(
        radius: const Radius.circular(AppRadius.sm),
        thickness: WidgetStateProperty.resolveWith<double?>((
          Set<WidgetState> states,
        ) {
          return states.contains(WidgetState.hovered) ? 8 : 5;
        }),
        thumbColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          final double opacity = states.contains(WidgetState.hovered)
              ? 0.56
              : 0.30;
          return palette.textMutedColor.withValues(alpha: opacity);
        }),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark ? palette.surfaceColor : const Color(0xFF101624),
          borderRadius: AppRadius.all(AppRadius.sm),
        ),
        textStyle: TextStyle(
          fontFamily: faces.first,
          fontFamilyFallback: faces.sublist(1),
          color: Colors.white,
        ),
      ),
    );
  }
}
