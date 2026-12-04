import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';

void main() {
  test('neutral surfaces stay constant when the selected accent changes', () {
    for (final make in [AppTheme.light, AppTheme.dark, AppTheme.oled]) {
      final aqua = EditorialTheme.fromLegacy(make(accent: Colors.cyan));
      final rose = EditorialTheme.fromLegacy(make(accent: Colors.pink));
      expect(aqua.colorScheme.primary, isNot(rose.colorScheme.primary));
      expect(aqua.scaffoldBackgroundColor, rose.scaffoldBackgroundColor);
      final a = aqua.colorScheme;
      final b = rose.colorScheme;
      expect(
        [
          a.surface,
          a.surfaceContainerLowest,
          a.surfaceContainerLow,
          a.surfaceContainer,
          a.surfaceContainerHigh,
          a.surfaceContainerHighest,
          a.surfaceBright,
          a.surfaceDim,
        ],
        [
          b.surface,
          b.surfaceContainerLowest,
          b.surfaceContainerLow,
          b.surfaceContainer,
          b.surfaceContainerHigh,
          b.surfaceContainerHighest,
          b.surfaceBright,
          b.surfaceDim,
        ],
      );
      expect(a.surfaceTint, Colors.transparent);
      expect(a.onSurface, b.onSurface);
    }
    expect(
      EditorialTheme.fromLegacy(AppTheme.oled()).scaffoldBackgroundColor,
      Colors.black,
    );
  });

  test('all app themes use a particle-free press ripple', () {
    final List<ThemeData> themes = <ThemeData>[
      AppTheme.light(),
      AppTheme.dark(),
      AppTheme.oled(),
    ];

    for (final ThemeData theme in themes) {
      expect(theme.splashFactory, same(InkRipple.splashFactory));
      expect(theme.splashFactory, isNot(same(InkSparkle.splashFactory)));
    }
  });
}
