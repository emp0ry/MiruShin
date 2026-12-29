import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/widgets/page_back_button.dart';
import 'package:mirushin/features/home_widgets/widget_data.dart';
import 'package:mirushin/features/home_widgets/widget_kind.dart';
import 'package:mirushin/features/home_widgets/widget_sources.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/settings/application/update_checker_provider.dart';
import 'package:mirushin/features/tracking/application/anilist_favorite_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final signedIn in [true, false]) {
    final profile = signedIn ? 'AniList' : 'local';
    testWidgets(
      'History opens from the $profile profile and Back returns there',
      (tester) async {
        final router = await _open(
          tester,
          AppRoutes.profile,
          signedIn: signedIn,
        );
        final identity = find.text(
          signedIn ? 'Viewer' : 'Want the full profile?',
        );
        expect(identity, findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'History'));
        await tester.pumpAndSettle();
        expect(router.state.uri.toString(), '/profile/history');
        expect(find.text('Far Horizon'), findsOneWidget);
        expect(find.text('Moon Letters'), findsOneWidget);

        await tester.tap(find.byType(PageBackButton));
        await tester.pumpAndSettle();
        expect(router.state.uri.path, AppRoutes.profile);
        expect(identity, findsOneWidget);
        expect(router.canPop(), isFalse);
      },
    );
  }

  testWidgets('another profile hides personal History', (tester) async {
    await _open(tester, AppRoutes.profileUserPath(2));
    expect(find.text('Mika'), findsOneWidget);
    expect(find.text('Overview'), findsOneWidget);
    expect(find.text('History'), findsNothing);
  });

  testWidgets('the old widget URL opens profile History', (tester) async {
    final router = await _open(tester, '/library/history');
    expect(router.state.uri.toString(), AppRoutes.profileHistory);
    expect(find.text('Moon Letters'), findsOneWidget);
  });

  testWidgets('All four history filters remain reachable on a small phone', (
    tester,
  ) async {
    final router = await _open(tester, AppRoutes.profileHistory);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip).hitTestable(), findsNWidgets(4));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Film & TV'));
    await tester.pumpAndSettle();
    expect(router.state.uri.queryParameters['category'], 'screen');
    expect(find.text('Far Horizon'), findsNothing);
    expect(find.text('Moon Letters'), findsNothing);
  });

  testWidgets('History keeps category in the URL and search text local', (
    tester,
  ) async {
    const path = AppRoutes.profileHistory;
    final router = await _open(tester, '$path?category=manga');
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Today'), findsNothing);
    expect(find.text('Moon Letters'), findsOneWidget);
    expect(find.text('Far Horizon'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Anime'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), '$path?category=anime');
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsNothing);
    expect(find.text('Far Horizon'), findsOneWidget);
    expect(find.text('Moon Letters'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Manga'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), '$path?category=manga');
    expect(find.text('Moon Letters'), findsOneWidget);
    expect(find.text('Far Horizon'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), path);
    expect(find.text('Far Horizon'), findsOneWidget);
    expect(find.text('Moon Letters'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'hOrIZon');
    await tester.pumpAndSettle();
    expect(find.text('Far Horizon'), findsOneWidget);
    expect(find.text('Moon Letters'), findsNothing);
    expect(router.state.uri.toString(), path);

    await tester.tap(find.byType(PageBackButton));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, AppRoutes.profile);
  });
}

class _Settings extends SettingsController {
  @override
  SettingsState build() => SettingsState(
    anilistViewerId: 1,
    anilistAccessToken: 'test',
    anilistExpiresAt: DateTime.utc(2100),
  );
}

class _InboxClient extends AniListApiClient {
  @override
  Future<int> unreadNotifications() async => 0;
}

Future<GoRouter> _open(
  WidgetTester tester,
  String location, {
  bool signedIn = true,
}) async {
  const empty = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = buildAppRouter(location);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (signedIn) settingsProvider.overrideWith(_Settings.new),
        trackerLocalAnimeLibraryProvider.overrideWith((ref) async => empty),
        trackerLocalMangaLibraryProvider.overrideWith((ref) async => empty),
        libraryActivityProvider.overrideWith((ref) => Stream.value([])),
        updateCheckerProvider.overrideWith((ref) async => null),
        anilistApiClientProvider.overrideWithValue(_InboxClient()),
        anilistFavoriteProvider.overrideWithBuild((ref, _) => const {}),
        aniListViewerProfileProvider.overrideWith(
          (ref) async => const AniListUserProfile(id: 1, name: 'Viewer'),
        ),
        aniListUserProfileProvider(2).overrideWith(
          (ref) async => const AniListUserProfile(id: 2, name: 'Mika'),
        ),
        aniListProfileFavouritesProvider.overrideWith((ref, id) async => {}),
        aniListActivitiesProvider.overrideWith(
          (ref, query) async =>
              const AniListPagedChunk(items: [], hasNextPage: false),
        ),
        homeSnapshotProvider((
          mask: 1 << HomeKind.history.index,
          russian: false,
        )).overrideWithValue(_snapshot(signedIn)),
      ],
      child: MaterialApp.router(
        theme: AppTheme.dark(),
        routerConfig: router,
        localizationsDelegates: const [LibraryTestLabels()],
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

HomeSnapshot _snapshot(bool signedIn) {
  final now = DateTime(2026, 12, 29, 12);
  final entries = [
    for (final (id, title, type) in const [
      (21, 'Far Horizon', MediaType.anime),
      (23, 'Moon Letters', MediaType.manga),
    ])
      AniListAnimeListEntry(
        id: id,
        status: AniListListStatus.current,
        progress: 3,
        mediaItem: MediaItem.fromJson({
          'id': type == MediaType.manga ? 'anilist:manga:$id' : 'anilist:$id',
          'type': type.name,
          'title': title,
          'externalIds': {'anilist': '$id', 'anilist_is_adult': 'false'},
        }),
      ),
  ];
  return HomeSnapshot(
    now: now,
    russian: false,
    signedIn: signedIn,
    policy: const ContentSafetyPolicy(),
    entries: entries,
    events: [
      for (final (index, entry) in entries.indexed)
        (
          id: entry.mediaItem.id,
          at: now.subtract(Duration(days: index)),
          progress: entry.progress,
          part: 3.0,
          volumes: 0,
          completed: false,
        ),
    ],
  );
}
