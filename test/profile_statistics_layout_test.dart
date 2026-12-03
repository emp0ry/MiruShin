import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('ru'));
  });
  testWidgets(
    'Russian statistics wrap at narrow widths and switch media type',
    (tester) async {
      tester.view.physicalSize = const Size(358, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            aniListViewerProfileProvider.overrideWith(
              (ref) async => const AniListUserProfile(
                id: 1,
                name: 'Viewer',
                animeStats: AniListUserStatistics(
                  count: 26,
                  minutesWatched: 7536,
                  episodesWatched: 314,
                  meanScore: 79.4,
                  scores: [AniListStatisticValue(label: '80', count: 13)],
                ),
                mangaStats: AniListUserStatistics(count: 7, chaptersRead: 89),
              ),
            ),
          ],
          child: MaterialApp(
            theme: EditorialTheme.fromLegacy(AppTheme.oled()),
            locale: const Locale('ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.6)),
              child: child!,
            ),
            home: const Scaffold(body: ProfileStatisticsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('314'), findsOneWidget);
      expect(find.text('Минут просмотра'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Манга'));
      await tester.pumpAndSettle();
      expect(find.text('89'), findsOneWidget);
      expect(find.text('314'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
