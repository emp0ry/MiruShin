import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_theme_extension.dart';

/// The application theme outside the playback route. It also supplies the
/// surface and control styles used by presentation-only menus in the player.
abstract final class EditorialTheme {
  static ThemeData fromLegacy(ThemeData legacy) {
    final bool dark = legacy.brightness == Brightness.dark;
    final AppThemeExtension original =
        legacy.extension<AppThemeExtension>() ??
        (dark ? AppThemeExtension.dark() : AppThemeExtension.light());
    final neutralDark = dark && legacy.scaffoldBackgroundColor != Colors.black;
    final Color background = neutralDark
        ? const Color(0xFF101114)
        : legacy.scaffoldBackgroundColor;
    final Color surface = neutralDark
        ? const Color(0xFF1A1C20)
        : original.surfaceColor;
    final Color raised = neutralDark
        ? const Color(0xFF23252A)
        : original.surfaceSoftColor;
    final Color line = Color.alphaBlend(
      original.textPrimaryColor.withValues(alpha: dark ? 0.11 : 0.14),
      surface,
    );
    final Color ink = original.textPrimaryColor;
    final Color muted = original.textSecondaryColor;
    final Color subtle = _legibleAccent(original.textMutedColor, surface, dark);
    final Color requested = legacy.colorScheme.primary;
    final Color accent = _legibleAccent(requested, surface, dark);
    final Color onAccent = accent.computeLuminance() > 0.18
        ? AppColors.background
        : Colors.white;
    final ColorScheme scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: legacy.brightness,
        ).copyWith(
          primary: accent,
          onPrimary: onAccent,
          surface: surface,
          surfaceContainer: surface,
          surfaceContainerHigh: raised,
          surfaceContainerHighest: raised,
          onSurface: ink,
          onSurfaceVariant: muted,
          outline: subtle,
          outlineVariant: line,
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
      fontFamily: 'Rubik',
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
      focusColor: accent.withValues(alpha: 0.24),
      extensions: <ThemeExtension<dynamic>>[palette],
      textTheme: type.copyWith(
        displayLarge: type.displayLarge?.copyWith(
          fontFamily: 'Rubik',
          fontSize: 46,
          letterSpacing: -1.6,
          fontWeight: FontWeight.w600,
          height: 1.04,
        ),
        headlineLarge: type.headlineLarge?.copyWith(
          fontSize: 31,
          letterSpacing: -1,
          fontWeight: FontWeight.w600,
          height: 1.12,
        ),
        headlineMedium: type.headlineMedium?.copyWith(
          fontSize: 22,
          letterSpacing: -0.6,
          fontWeight: FontWeight.w600,
          height: 1.18,
        ),
        titleLarge: type.titleLarge?.copyWith(fontWeight: FontWeight.w500),
        titleMedium: type.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        bodyLarge: type.bodyLarge?.copyWith(
          height: 1.5,
          color: ink,
          fontWeight: FontWeight.w400,
          fontVariations: const [FontVariation.weight(400)],
        ),
        bodyMedium: type.bodyMedium?.copyWith(
          color: muted,
          fontVariations: const [FontVariation.weight(400)],
          fontWeight: FontWeight.w400,
          height: 1.45,
        ),
        labelLarge: type.labelLarge?.copyWith(fontWeight: FontWeight.w600),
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
            (states) => states.contains(WidgetState.selected)
                ? Color.alphaBlend(accent.withValues(alpha: .18), raised)
                : raised,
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
          fontWeight: FontWeight.w400,
        ),
      ),
      appBarTheme: legacy.appBarTheme.copyWith(foregroundColor: ink),
      cardTheme: legacy.cardTheme.copyWith(color: surface, shape: shape),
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
          textStyle: const TextStyle(fontWeight: FontWeight.bold),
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
              textStyle: const TextStyle(fontWeight: FontWeight.w600),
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
        labelStyle: TextStyle(color: ink, fontWeight: FontWeight.w600),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 60,
        backgroundColor: surface,
        indicatorColor: Colors.transparent,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) => TextStyle(
            color: states.contains(WidgetState.selected) ? accent : muted,
            fontFamily: 'Rubik',
            fontSize: 11,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w400,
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
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
        actionTextColor: scheme.inversePrimary,
        shape: shape,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.disabled)) return subtle;
          return states.contains(WidgetState.selected) ? onAccent : muted;
        }),
        trackColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
          if (states.contains(WidgetState.disabled)) return raised;
          return states.contains(WidgetState.selected)
              ? accent
              : Color.alphaBlend(muted.withValues(alpha: .25), raised);
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((
          Set<WidgetState> states,
        ) {
          return Colors.transparent;
        }),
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
        textStyle: TextStyle(color: scheme.onInverseSurface, fontSize: 12),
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
