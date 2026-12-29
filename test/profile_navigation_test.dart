import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/page_back_button.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/settings/application/update_checker_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('social tabs keep loaded lists and Back retraces profile links', (
    tester,
  ) async {
    final client = _ProfileClient();
    final router = await _open(tester, client, AppRoutes.notifications);
    expect(find.text('AniList not connected'), findsOneWidget);
    expect(find.byType(PageBackButton), findsOneWidget);
    const social = '/profile/user/2/social';
    router.push('$social?tab=followers');
    await tester.pumpAndSettle();
    expect(find.text('Viewer'), findsOneWidget);
    await tester.tap(find.text('Comments'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), '$social?tab=comments');
    await tester.tap(find.text('Followers'));
    await tester.pumpAndSettle();
    expect(client.socialLoads, 1);
    expect(router.state.uri.toString(), '$social?tab=followers');

    await tester.tap(find.text('Viewer'));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, AppRoutes.profileUserPath(1));
    await _back(tester);
    expect(router.state.uri.toString(), '$social?tab=followers');
    expect(client.socialLoads, 1);
    await _back(tester);
    expect(router.state.uri.path, AppRoutes.notifications);
    expect(router.canPop(), isFalse);
  });

  testWidgets(
    'a favourites URL change restores category search without reloading',
    (tester) async {
      const path = '/profile/user/2/favourites';
      final client = _ProfileClient();
      final router = await _open(tester, client, '$path?category=manga');
      final loads = client.favouriteLoads;
      expect(find.text('Moon Letters'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'private');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Anime'));
      await tester.pumpAndSettle();
      expect(router.state.uri.toString(), '$path?category=anime');
      expect(find.text('Far Horizon'), findsOneWidget);
      router.go('$path?category=manga');
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'private',
      );
      expect(client.favouriteLoads, loads);
    },
  );

  testWidgets('activities and feed restore URL filters and keep search local', (
    tester,
  ) async {
    final client = _ProfileClient();
    final router = await _open(
      tester,
      client,
      '/profile/activities?category=posts',
    );
    expect(client.activityTypes.single, ['TEXT']);
    await tester.enterText(find.byType(TextField), 'private');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Manga'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), '/profile/activities?category=manga');
    expect(client.activityTypes.last, ['MANGA_LIST']);
    router.go('/profile/activities?category=messages');
    await tester.pumpAndSettle();
    expect(client.activityTypes.last, ['MESSAGE']);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'private',
    );

    router.push('/profile/feed?tab=following');
    await tester.pumpAndSettle();
    expect(client.followingOnly, isTrue);
    await tester.tap(find.text('Global'));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), AppRoutes.profileFeed);
    await _back(tester);
    expect(
      router.state.uri.toString(),
      '/profile/activities?category=messages',
    );
  });

  testWidgets('statistics and reviews respond to updated route parameters', (
    tester,
  ) async {
    final client = _ProfileClient();
    final router = await _open(
      tester,
      client,
      '/profile/statistics?type=manga',
    );
    final picker = find.byKey(const ValueKey('statistics-media-picker'));
    expect(tester.widget<SegmentedButton<bool>>(picker).selected, {false});
    await tester.tap(find.descendant(of: picker, matching: find.text('Anime')));
    await tester.pumpAndSettle();
    expect(router.state.uri.toString(), AppRoutes.profileStatistics);
    router.go('/profile/statistics?type=manga');
    await tester.pumpAndSettle();
    expect(tester.widget<SegmentedButton<bool>>(picker).selected, {false});

    router.push('/profile/user/2/reviews?type=manga&sort=highest');
    await tester.pumpAndSettle();
    expect(client.reviewLoads.single, ('MANGA', 'RATING_DESC'));
    await tester.tap(find.text('Anime'));
    await tester.pumpAndSettle();
    expect(router.state.uri.queryParameters, {
      'type': 'anime',
      'sort': 'highest',
    });
    expect(client.reviewLoads.last, ('ANIME', 'RATING_DESC'));
    router.go('/profile/user/2/reviews?type=invalid&sort=invalid');
    await tester.pumpAndSettle();
    expect(client.reviewLoads.last, (null, 'CREATED_AT_DESC'));
  });

  testWidgets('an unavailable user still has a way back to the inbox', (
    tester,
  ) async {
    final router = await _open(
      tester,
      _ProfileClient(),
      AppRoutes.notifications,
    );
    router.push(AppRoutes.profileUserPath(42));
    await tester.pumpAndSettle();
    expect(find.text('User not found'), findsOneWidget);
    await _back(tester);
    expect(router.state.uri.path, AppRoutes.notifications);
  });
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byType(PageBackButton));
  await tester.pumpAndSettle();
}

Future<GoRouter> _open(
  WidgetTester tester,
  _ProfileClient client,
  String location,
) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = buildAppRouter(location);
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        updateCheckerProvider.overrideWith((ref) async => null),
        aniListViewerIdProvider.overrideWithValue(1),
        aniListSignedInProvider.overrideWithValue(true),
        aniListProfileClientProvider.overrideWithValue(client),
        anilistApiClientProvider.overrideWithValue(client),
        aniListUserProfileProvider.overrideWith((ref, id) async => null),
        aniListViewerProfileProvider.overrideWith(
          (ref) async => const AniListUserProfile(id: 1, name: 'Viewer'),
        ),
        aniListProfileFavouritesProvider.overrideWith((ref, id) async => {}),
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

class _ProfileClient extends AniListApiClient {
  int socialLoads = 0;
  int favouriteLoads = 0;
  final activityTypes = <List<String>?>[];
  final reviewLoads = <(String?, String)>[];
  bool? followingOnly;

  @override
  Future<int> unreadNotifications() async => 0;

  @override
  Future<AniListPagedChunk<AniListUserSnippet>> fetchSocialUsers({
    required int userId,
    required bool following,
    int page = 1,
  }) async {
    socialLoads++;
    return AniListPagedChunk(
      items: [if (!following) const AniListUserSnippet(id: 1, name: 'Viewer')],
      hasNextPage: false,
    );
  }

  @override
  Future<AniListPagedChunk<AniListForumComment>> fetchSocialComments({
    required int userId,
    int page = 1,
  }) async => const AniListPagedChunk(items: [], hasNextPage: false);

  @override
  Future<AniListPagedChunk<MediaItem>> fetchFavouritePage({
    required int userId,
    required AniListFavouriteKind kind,
    int page = 1,
  }) async {
    favouriteLoads++;
    final manga = kind == AniListFavouriteKind.manga;
    return AniListPagedChunk(
      items: [
        if (manga || kind == AniListFavouriteKind.anime)
          MediaItem(
            id: manga ? 'anilist:manga:2' : 'anilist:1',
            title: manga ? 'Moon Letters' : 'Far Horizon',
            originalTitle: '',
            overview: '',
            type: manga ? MediaType.manga : MediaType.anime,
            year: 2026,
            posterUrl: '',
            backdropUrl: '',
            rating: 0,
            genres: const [],
            sourceProvider: 'AniList',
            externalIds: {
              'anilist': manga ? '2' : '1',
              'anilist_is_adult': 'false',
            },
            statusLabel: 'RELEASING',
          ),
      ],
      hasNextPage: false,
    );
  }

  @override
  Future<AniListPagedChunk<AniListActivity>> fetchActivities({
    int? userId,
    int? userIdNot,
    bool? isFollowing,
    bool? hasRepliesOrText,
    List<String>? typeIn,
    int page = 1,
    int perPage = 50,
    bool authenticated = true,
  }) async {
    activityTypes.add(typeIn);
    followingOnly = isFollowing;
    return const AniListPagedChunk(items: [], hasNextPage: false);
  }

  @override
  Future<AniListPagedChunk<AniListReviewItem>> fetchUserReviews({
    required int userId,
    int page = 1,
    String? mediaType,
    String sort = 'CREATED_AT_DESC',
  }) async {
    reviewLoads.add((mediaType, sort));
    return const AniListPagedChunk(items: [], hasNextPage: false);
  }
}
