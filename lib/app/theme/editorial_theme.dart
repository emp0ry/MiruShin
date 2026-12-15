import 'package:flutter/material.dart';

import 'app_theme_extension.dart';

/// The application theme outside the playback route. It also supplies the
/// surface and control styles used by presentation-only menus in the player.
abstract final class EditorialTheme {
  static ThemeData fromLegacy(ThemeData legacy) {
    final bool dark = legacy.brightness == Brightness.dark;
    final AppThemeExtension original =
        legacy.extension<AppThemeExtension>() ??
        (dark ? AppThemeExtension.dark() : AppThemeExtension.light());
    final Color background = legacy.scaffoldBackgroundColor;
    final Color surface = legacy.colorScheme.surface;
    final Color raised = legacy.colorScheme.surfaceContainerHigh;
    final Color line = legacy.colorScheme.outlineVariant;
    final Color ink = original.textPrimaryColor;
    final Color muted = original.textSecondaryColor;
    final Color subtle = _legibleAccent(original.textMutedColor, surface, dark);
    final Color requested = legacy.colorScheme.primary;
    final Color accent = _legibleAccent(requested, surface, dark);
    final Color onAccent = accent.computeLuminance() > 0.179
        ? Colors.black
        : Colors.white;
    final Color selection = Color.alphaBlend(
      accent.withValues(alpha: dark ? .18 : .11),
      raised,
    );
    final ColorScheme scheme = legacy.colorScheme.copyWith(
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: selection,
      onPrimaryContainer: ink,
      secondaryContainer: selection,
      onSecondaryContainer: ink,
      outline: subtle,
    );
    final AppThemeExtension palette = original.copyWith(
      surfaceColor: surface,
      surfaceSoftColor: raised,
      shellGradient: LinearGradient(colors: [background, background]),
      borderColor: line,
      textMutedColor: subtle,
      heroOverlayGradient: const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          Color(0x10070A12),
          Color(0x94070A12),
          Color(0xFC070A12),
        ],
        stops: <double>[0.12, 0.55, 1],
      ),
    );
    final TextTheme type = legacy.textTheme.apply(
      bodyColor: ink,
      displayColor: ink,
    );
    final BorderRadius corners = BorderRadius.circular(10);
    final RoundedRectangleBorder shape = RoundedRectangleBorder(
      borderRadius: corners,
    );
    final OutlineInputBorder inputBorder = OutlineInputBorder(
      borderRadius: corners,
      borderSide: BorderSide.none,
    );
    return legacy.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      cardColor: surface,
      dividerColor: line,
      hoverColor: ink.withValues(alpha: dark ? .065 : .055),
      splashColor: ink.withValues(alpha: dark ? .10 : .085),
      highlightColor: ink.withValues(alpha: dark ? .11 : .08),
      focusColor: accent.withValues(alpha: 0.24),
      extensions: <ThemeExtension<dynamic>>[palette],
      textTheme: type.copyWith(
        displayLarge: type.displayLarge?.copyWith(
          fontSize: 44,
          letterSpacing: -1.0,
          fontWeight: FontWeight.w700,
          height: 1.12,
        ),
        headlineLarge: type.headlineLarge?.copyWith(
          fontSize: 31,
          letterSpacing: -0.65,
          fontWeight: FontWeight.w700,
          height: 1.12,
        ),
        headlineMedium: type.headlineMedium?.copyWith(
          fontSize: 22,
          letterSpacing: -0.3,
          fontWeight: FontWeight.w600,
          height: 1.18,
        ),
        titleLarge: type.titleLarge?.copyWith(fontWeight: FontWeight.w500),
        titleMedium: type.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        bodyLarge: type.bodyLarge?.copyWith(
          height: 1.5,
          letterSpacing: 0,
          color: ink,
          fontWeight: FontWeight.w500,
        ),
        bodyMedium: type.bodyMedium?.copyWith(
          color: muted,
          letterSpacing: 0,
          fontWeight: FontWeight.w500,
          height: 1.45,
        ),
        bodySmall: type.bodySmall?.copyWith(color: muted, letterSpacing: 0),
        labelLarge: type.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
        ),
        labelMedium: type.labelMedium?.copyWith(letterSpacing: 0),
        labelSmall: type.labelSmall?.copyWith(letterSpacing: 0),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: accent, width: 2)
                : BorderSide.none,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? selection : raised,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected) ? ink : muted,
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
          ),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        dividerColor: Colors.transparent,
        indicatorSize: TabBarIndicatorSize.label,
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(width: 2, color: accent),
        ),
        labelColor: ink,
        unselectedLabelColor: muted,
        labelStyle: type.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        unselectedLabelStyle: type.labelLarge?.copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
      appBarTheme: legacy.appBarTheme.copyWith(foregroundColor: ink),
      cardTheme: legacy.cardTheme.copyWith(
        color: surface,
        shape: shape,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
      bottomSheetTheme: legacy.bottomSheetTheme.copyWith(
        backgroundColor: surface,
        modalBackgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        ),
      ),
      dialogTheme: legacy.dialogTheme.copyWith(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: shape,
        elevation: 5,
      ),
      inputDecorationTheme: legacy.inputDecorationTheme.copyWith(
        filled: true,
        fillColor: raised,
        hintStyle: TextStyle(color: subtle),
        prefixIconColor: muted,
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: accent, width: 2),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: onAccent,
          minimumSize: const Size(44, 40),
          shape: shape,
          textStyle: type.labelLarge?.copyWith(fontWeight: FontWeight.bold),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style:
            OutlinedButton.styleFrom(
              backgroundColor: raised,
              foregroundColor: ink,
              minimumSize: const Size(44, 40),
              side: BorderSide.none,
              shape: shape,
              textStyle: type.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ).copyWith(
              side: WidgetStateProperty.resolveWith<BorderSide>(
                (Set<WidgetState> states) =>
                    states.contains(WidgetState.focused)
                    ? BorderSide(color: accent, width: 2)
                    : BorderSide.none,
              ),
            ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          shape: shape,
          foregroundColor: muted,
          highlightColor: accent.withValues(alpha: 0.22),
          focusColor: accent.withValues(alpha: 0.28),
        ),
      ),
      chipTheme: legacy.chipTheme.copyWith(
        backgroundColor: raised,
        selectedColor: Color.alphaBlend(accent.withValues(alpha: 0.20), raised),
        side: BorderSide.none,
        shape: shape,
        labelStyle: type.labelLarge?.copyWith(
          color: ink,
          fontWeight: FontWeight.w500,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 60,
        backgroundColor: surface,
        indicatorColor: Colors.transparent,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => type.labelSmall!.copyWith(
            color: states.contains(WidgetState.selected) ? accent : muted,
            fontSize: 11,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w500,
          ),
        ),
      ),
      navigationRailTheme: legacy.navigationRailTheme.copyWith(
        indicatorColor: Colors.transparent,
        selectedIconTheme: IconThemeData(color: accent),
        unselectedIconTheme: IconThemeData(color: muted),
        selectedLabelTextStyle: TextStyle(
          color: accent,
          fontWeight: FontWeight.w500,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: muted,
          fontWeight: FontWeight.w600,
        ),
      ),
      snackBarTheme: legacy.snackBarTheme.copyWith(
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: type.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        actionTextColor: scheme.inversePrimary,
        shape: shape,
      ),
      sliderTheme: legacy.sliderTheme.copyWith(
        activeTrackColor: accent,
        inactiveTrackColor: raised,
        thumbColor: accent,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: raised,
      ),
      tooltipTheme: legacy.tooltipTheme.copyWith(
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(6),
        ),
        textStyle: type.labelMedium?.copyWith(
          color: scheme.onInverseSurface,
          fontSize: 12,
        ),
      ),
    );
  }

  static Color _legibleAccent(Color color, Color background, bool dark) {
    final Color target = dark ? Colors.white : Colors.black;
    final double backgroundLuminance = background.computeLuminance();
    Color result = Color.alphaBlend(color, background);
    for (int step = 0; step < 16; step++) {
      final double luminance = result.computeLuminance();
      final double contrast = dark
          ? (luminance + 0.05) / (backgroundLuminance + 0.05)
          : (backgroundLuminance + 0.05) / (luminance + 0.05);
      if (contrast >= 4.8) break;
      result = Color.lerp(result, target, 0.13)!;
    }
    return result;
  }
}
