import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/core/widgets/app_logo.dart';

void main() {
  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('MiruShin keeps its tagline and catalog labels in $locale', (
      tester,
    ) async {
      await tester.runAsync(() => AppLocalizations.load(locale));
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const Scaffold(
            body: SizedBox(
              width: 220,
              child: Column(
                children: [
                  AppLogo(),
                  AppLogo(taglineOverride: 'AniList'),
                  AppLogo(compact: true),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('A New Way to Watch.'), findsOneWidget);
      expect(find.text('AniList'), findsOneWidget);
      expect(find.text('MiruShin'), findsNWidgets(2));
      expect(find.text('新'), findsNWidgets(3));
    });
  }
}
