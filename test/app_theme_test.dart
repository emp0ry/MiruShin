import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';

void main() {
  test(
    'custom accents keep text legible across light, dark and black surfaces',
    () {
      double contrast(Color a, Color b) {
        final x = a.computeLuminance() + .05;
        final y = b.computeLuminance() + .05;
        return x > y ? x / y : y / x;
      }

      for (final make in [AppTheme.light, AppTheme.dark, AppTheme.oled]) {
        for (final rgb in [
          0x000000,
          0xffffff,
          0xe7c115,
          0x187e8c,
          0xbb5cf4,
          0xaabbd3,
        ]) {
          final selected = Color(0xff000000 | rgb);
          final base = make(accent: selected);
          expect(base.colorScheme.primary, selected);
          final scheme = EditorialTheme.fromLegacy(base).colorScheme;
          expect(
            contrast(scheme.primary, scheme.onPrimary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.primary, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.primaryContainer, scheme.onPrimaryContainer),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );
  test('buttons carry regional fonts and tabs use the active palette', () {
    for (final make in [AppTheme.light, AppTheme.dark, AppTheme.oled]) {
      final base = make(accent: Colors.teal, locale: const Locale('ja'));
      final theme = EditorialTheme.fromLegacy(base);
      for (final variant in [base, theme]) {
        for (final style in [
          variant.filledButtonTheme.style,
          variant.outlinedButtonTheme.style,
        ]) {
          final text = style!.textStyle!.resolve({});
          expect(text!.fontFamily, 'M PLUS Rounded 1c');
          expect(text.fontFamilyFallback, contains('Noto Sans JP'));
        }
      }
      final line = theme.tabBarTheme.indicator! as UnderlineTabIndicator;
      expect(line.borderSide.color, theme.colorScheme.primary);
      expect(line.borderSide.width, 2);
      expect(theme.tabBarTheme.indicatorSize, TabBarIndicatorSize.label);
    }
  });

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
