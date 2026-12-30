import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/features/tracking/presentation/anilist_entry_editor.dart';
import 'package:mirushin/shared/utils/score_label.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets('only filled rating stars are yellow in ${theme.brightness}', (
      tester,
    ) async {
      double? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: const [AppLocalizations.delegate],
          home: Scaffold(
            body: AniListScoreEditor(
              score: 8,
              format: 'POINT_5',
              onChanged: (value) => selected = value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final filled = find.byIcon(Icons.star_rounded);
      final empty = find.byIcon(Icons.star_border_rounded);
      expect(filled, findsNWidgets(4));
      expect(
        tester.widgetList<Icon>(filled).map((icon) => icon.color),
        everyElement(const Color(0xFFFFD166)),
      );
      expect(
        tester.widget<Icon>(empty).color,
        theme.colorScheme.onSurfaceVariant,
      );
      await tester.tap(empty);
      expect(selected, 10);
    });
  }

  test('inline ratings retain their text and style around the star', () {
    const base = TextStyle(
      color: Colors.grey,
      decoration: TextDecoration.lineThrough,
    );
    for (final label in ['2026 · ★ 8.4 · 12 ep.', '★ 9/10', '4 ★']) {
      final text = ratingText(label, style: base);
      expect(text.style, base);
      final span = text.textSpan! as TextSpan;
      expect(span.toPlainText(), label);
      for (final child in span.children!.cast<TextSpan>()) {
        expect(
          child.style?.color,
          child.text == '★' ? AppColors.warning : null,
        );
      }
    }
    expect(ratingText('8.5').data, '8.5');
  });
}
