import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/profile/domain/statistics_scores.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppLocalizations.load(const Locale('ru'));
  });
  test('AniList bucket labels follow the units of each scoring format', () {
    final shortScale = StatisticsScores.fromAniList(const [
      AniListStatisticValue(label: '2', count: 40),
      AniListStatisticValue(label: '3', count: 67),
      AniListStatisticValue(label: '0', count: 12),
    ], 'POINT_3');
    expect(shortScale.scale, 3);
    expect(shortScale.buckets, [(score: 2, count: 40), (score: 3, count: 67)]);

    final decimal = StatisticsScores.fromAniList(const [
      AniListStatisticValue(label: '5', count: 2),
      AniListStatisticValue(label: '85', count: 42),
      AniListStatisticValue(label: '95', count: 33),
    ], 'POINT_10_DECIMAL');
    expect(decimal.scale, 10);
    expect(decimal.buckets.map((entry) => entry.score), [0.5, 8.5, 9.5]);

    final staleFormat = StatisticsScores.fromAniList(const [
      AniListStatisticValue(label: '85', count: 42),
    ], 'POINT_3');
    expect(staleFormat.scale, 100);
    expect(staleFormat.buckets.single.score, 85);
  });

  testWidgets(
    'Russian statistics wrap at narrow widths and switch media type',
    (tester) async {
      tester.view.physicalSize = const Size(358, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var profileLoads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            aniListViewerProfileProvider.overrideWith(
              (ref) async => AniListUserProfile(
                id: 1,
                name: 'Viewer',
                scoreFormat: 'POINT_3',
                animeStats: const AniListUserStatistics(
                  count: 26,
                  minutesWatched: 7536,
                  episodesWatched: 314,
                  meanScore: 79.4,
                  scores: [
                    AniListStatisticValue(label: '2', count: 13),
                    AniListStatisticValue(label: '3', count: 9),
                  ],
                  lengths: [AniListStatisticValue(label: '7-16', count: 13)],
                  statuses: [
                    AniListStatisticValue(label: 'CURRENT', count: 13),
                  ],
                ),
                mangaStats: AniListUserStatistics(
                  count: 7,
                  chaptersRead: 89 + profileLoads++,
                ),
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
      expect(
        find.byKey(const ValueKey('statistics-score-histogram')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('statistics-length-chart')),
        findsOneWidget,
      );
      expect(find.text('Минут просмотра'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Манга'));
      await tester.pumpAndSettle();
      expect(find.text('89'), findsOneWidget);
      expect(find.text('314'), findsNothing);

      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, 400),
      );
      await tester.pumpAndSettle();
      expect(profileLoads, 2);
      expect(find.text('90'), findsOneWidget);
      expect(find.text('314'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
