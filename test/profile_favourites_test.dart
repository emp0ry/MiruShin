import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/domain/anilist_profile_models.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';
import 'package:mirushin/features/tracking/application/anilist_favorite_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  if (!kIsWeb) setUpAll(() async => AppLocalizations.load(const Locale('en')));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'visible categories follow local favourites and share poster cards',
    (tester) async {
      final anime = _item(1, 'Short title', year: 2020);
      final manga = _item(
        2,
        'A much longer title with multiple words',
        manga: true,
      );
      final client = _Client({
        (AniListFavouriteKind.anime, 1): _page([anime]),
        (AniListFavouriteKind.manga, 1): _page([manga]),
      });
      final container = await _pumpPage(tester, client);
      expect(find.byTooltip('Refresh'), findsNothing);
      final mangaRequests = client.calls
          .where((call) => call == (AniListFavouriteKind.manga, 1))
          .length;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(
        client.calls.where((call) => call == (AniListFavouriteKind.manga, 1)),
        hasLength(mangaRequests + 1),
      );
      expect(find.widgetWithText(ChoiceChip, 'Anime'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Manga'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Characters'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, 'Staff'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, 'Studios'), findsNothing);
      final oldPosterSize = tester.getSize(
        find.byKey(const ValueKey('media-poster-clip')),
      );

      final local =
          container.read(anilistFavoriteProvider.notifier) as _LocalFavourites;
      local.set({'anilist:1': false});
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text(manga.title), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('media-poster-clip'))),
        oldPosterSize,
      );

      local.set({'anilist:1': false, 'anilist:2': false});
      await tester.pumpAndSettle();
      expect(find.text('No favourites yet'), findsOneWidget);
      expect(find.byType(MediaPosterCard), findsNothing);

      local.set({'anilist:1': false, 'anilist:2': false, 'anilist:3': true});
      final newAnime = _item(3, 'Just favourited');
      container
          .read(aniListRecentlyFavouritedItemsProvider.notifier)
          .record(newAnime, true);
      await tester.pumpAndSettle();
      expect(find.text(newAnime.title), findsOneWidget);
      expect(find.text('No favourites yet'), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
    },
  );

  testWidgets(
    'search finds an alternate title on a later page and survives navigation',
    (tester) async {
      final more = Completer<AniListPagedChunk<MediaItem>>();
      final client = _Client({
        (AniListFavouriteKind.anime, 1): _page([
          _item(1, 'Short title'),
        ], more: true),
        (AniListFavouriteKind.anime, 2): more.future,
        (AniListFavouriteKind.studios, 1): _page([
          _item(9, 'Studio', entity: 'studio'),
        ]),
      });
      await _pumpPage(tester, client);
      expect(client.calls, isNot(contains((AniListFavouriteKind.anime, 2))));
      final search = find.byType(TextField);
      await tester.enterText(search, 'aLtErNaTe 名');
      await tester.pump();
      expect(client.calls, contains((AniListFavouriteKind.anime, 2)));
      expect(find.text('No matching favourites'), findsNothing);

      more.complete(
        _page([
          _item(4, 'Localized display title', aliases: ['Alternate 名']),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.text('Localized display title'), findsOneWidget);
      expect(find.text('Short title'), findsNothing);

      await tester.tap(find.text('Localized display title'));
      await tester.pumpAndSettle();
      expect(find.text('Opened anilist:4'), findsOneWidget);
      GoRouter.of(tester.element(find.text('Opened anilist:4'))).pop();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'aLtErNaTe 名');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Studios'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(find.byTooltip('Filter'), findsNothing);
      expect(find.text('Studio'), findsOneWidget);
      expect(find.text('2026'), findsNothing);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Anime'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'aLtErNaTe 名');
    },
  );

  testWidgets(
    'sorts by personal score in either direction and applies category filters',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final low = _item(1, 'A', genre: 'Drama', personalScore: 35, year: 2007);
      final high = _item(
        2,
        'B',
        genre: 'Action',
        personalScore: 90,
        year: 2020,
      );
      final noScore = _item(3, 'C', genre: 'Action', year: 2021);
      await _pumpPage(
        tester,
        _Client({
          (AniListFavouriteKind.anime, 1): _page([low, high, noScore]),
        }),
      );

      Iterable<String> titles() => tester
          .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
          .map((card) => card.item.title);
      expect(titles(), ['A', 'B', 'C']);
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Score ↓'));
      await tester.pumpAndSettle();
      expect(titles(), ['B', 'A', 'C']);

      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Score ↑'));
      await tester.pumpAndSettle();
      expect(titles(), ['A', 'B', 'C']);

      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, 'Action'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['B', 'C']);
      expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isTrue);

      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.longPress(find.widgetWithText(FilterChip, 'Action'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['A']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'other favourites use public owner progress across pages and ignore viewer changes',
    (tester) async {
      final first = _item(1, 'Low', genre: 'Drama', personalScore: 95);
      final second = _item(2, 'High', genre: 'Adventure', personalScore: 30);
      final third = _item(3, 'Unknown', genre: 'Mystery', personalScore: 99);
      final client =
          _Client({
              (AniListFavouriteKind.anime, 1): _page([first], more: true),
              (AniListFavouriteKind.anime, 2): _page([second, third]),
            })
            ..entries = [
              AniListAnimeListEntry(
                id: 11,
                status: AniListListStatus.completed,
                progress: 1,
                score: 2,
                mediaItem: first,
              ),
              AniListAnimeListEntry(
                id: 12,
                status: AniListListStatus.current,
                progress: 9,
                score: 9,
                mediaItem: second,
              ),
              AniListAnimeListEntry(
                id: 13,
                status: AniListListStatus.current,
                progress: 12,
                score: 10,
                mediaItem: third,
                private: true,
              ),
            ];
      final container = await _pumpPage(tester, client, userId: 73);
      (container.read(anilistFavoriteProvider.notifier) as _LocalFavourites)
          .set({'anilist:2': false});
      container
          .read(aniListRecentlyFavouritedItemsProvider.notifier)
          .record(_item(4, 'Local', genre: 'Local genre'), true);
      expect(client.entryCalls, isEmpty);
      List<String> titles() => tester
          .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
          .map((card) => card.item.title)
          .toList();
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Score ↓'));
      await tester.pumpAndSettle();
      expect(client.entryCalls, [(73, true)]);
      expect(titles(), ['High', 'Low', 'Unknown']);
      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilterChip, 'Local genre'), findsNothing);
      await tester.tap(find.widgetWithText(FilterChip, 'Adventure'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['High']);
      expect(client.entryCalls, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}

Future<ProviderContainer> _pumpPage(
  WidgetTester tester,
  _Client client, {
  int? userId,
}) async {
  final router = GoRouter(
    initialLocation: AppRoutes.profileFavourites,
    overridePlatformDefaultLocation: true,
    routes: [
      GoRoute(
        path: AppRoutes.profileFavourites,
        builder: (_, _) =>
            Scaffold(body: ProfileFavouritesPage(userId: userId)),
      ),
      GoRoute(
        path: AppRoutes.mediaDetails,
        builder: (_, state) =>
            Scaffold(body: Text('Opened ${(state.extra! as MediaItem).id}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        aniListViewerIdProvider.overrideWithValue(42),
        aniListProfileClientProvider.overrideWithValue(client),
        anilistFavoriteProvider.overrideWith(_LocalFavourites.new),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(ProfileFavouritesPage)),
  );
}

AniListPagedChunk<MediaItem> _page(
  List<MediaItem> items, {
  bool more = false,
}) => AniListPagedChunk(items: items, hasNextPage: more);

MediaItem _item(
  int id,
  String title, {
  bool manga = false,
  String? entity,
  int year = 2026,
  String? genre,
  int? personalScore,
  List<String> aliases = const [],
}) => MediaItem(
  id: 'anilist:${entity == null ? (manga ? 'manga:' : '') : '$entity:'}$id',
  title: title,
  originalTitle: title,
  type: manga ? MediaType.manga : MediaType.anime,
  overview: '',
  year: year,
  posterUrl: '',
  backdropUrl: '',
  rating: 8,
  genres: [?genre],
  sourceProvider: 'AniList',
  externalIds: {
    'anilist_is_adult': 'false',
    'anilist': '$id',
    if (personalScore != null)
      aniListFavouritePersonalScoreKey: '$personalScore',
  },
  statusLabel: 'FINISHED',
  aliases: aliases,
);

class _Client extends AniListApiClient {
  _Client(this.pages);

  final Map<(AniListFavouriteKind, int), FutureOr<AniListPagedChunk<MediaItem>>>
  pages;
  final List<(AniListFavouriteKind, int)> calls = [];
  final entryCalls = <(int, bool)>[];
  List<AniListAnimeListEntry> entries = [];

  @override
  Future<List<AniListAnimeListEntry>> fetchFavouriteListEntries({
    required int userId,
    required bool anime,
  }) async {
    entryCalls.add((userId, anime));
    return entries;
  }

  @override
  Future<AniListPagedChunk<MediaItem>> fetchFavouritePage({
    required int userId,
    required AniListFavouriteKind kind,
    int page = 1,
  }) async {
    calls.add((kind, page));
    return pages[(kind, page)] ?? _page([]);
  }
}

class _LocalFavourites extends AniListFavoriteController {
  @override
  Map<String, bool> build() => const {};

  void set(Map<String, bool> next) => state = next;
}
