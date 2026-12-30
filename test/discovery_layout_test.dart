import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/include_exclude_filter_chip.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/catalog/application/catalog_repository.dart';
import 'package:mirushin/features/discovery/presentation/discovery_page.dart';
import 'package:mirushin/features/media_details/presentation/catalog_entity_card.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/calendar_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await AppLocalizations.load(const Locale('en'));
  });

  setUp(() {
    binding.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(binding.platformDispatcher.clearLocaleTestValue);
    SharedPreferences.setMockInitialValues(<String, Object>{
      'catalog.mode': 'anilist',
      'settings.appLanguage': 'en',
    });
  });

  testWidgets(
    'Entity tabs search their own directory and keep state without title controls',
    (tester) async {
      final requests = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              final query = o.data['query'] as String;
              final field = [
                'characters',
                'staff',
                'studios',
              ].singleWhere((k) => query.contains('$k(search:'));
              final search = o.data['variables']['search'] as String?;
              requests.add('$field:$search');
              if (search != null) expect(query, contains('SEARCH_MATCH'));
              final label = search ?? 'Popular $field';
              h.resolve(
                Response(
                  requestOptions: o,
                  data: {
                    'data': {
                      'Page': {
                        'pageInfo': {'hasNextPage': false},
                        field: [
                          {
                            'id': 1,
                            'name': field == 'studios'
                                ? label
                                : {'full': label},
                          },
                        ],
                      },
                    },
                  },
                ),
              );
            },
          ),
        );
      await _pumpDiscovery(
        tester,
        const Size(1280, 860),
        filterClient: AniListApiClient(dio: dio),
      );
      await tester.tap(find.text('Characters').first);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('discovery-filters-button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('discovery-random-button')),
        findsNothing,
      );
      expect(requests, ['characters:null']);
      final firstCard = tester.widget<CatalogEntityCard>(
        find.byKey(const ValueKey('anilist:character:1')),
      );
      expect(firstCard.entity.name, 'Popular characters');
      expect(find.byType(MediaPosterCard), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Asta');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('anilist:character:1')), findsOneWidget);
      await tester.tap(find.text('Staff').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('anilist:staff:1')), findsOneWidget);
      await tester.tap(find.text('Studios').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('anilist:studio:1')), findsOneWidget);
      await tester.tap(find.text('Characters').first);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'Asta',
      );
      expect(requests, [
        'characters:null',
        'characters:Asta',
        'staff:null',
        'studios:null',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Discovery uses local manga statuses and keeps anime with matching IDs separate',
    (tester) async {
      final library = TrackerLocalAnimeLibrary(
        canonical: true,
        pendingMutations: const [],
        folders: [
          for (final (i, status) in AniListListStatus.values.indexed)
            AniListAnimeListFolder(
              name: status.name,
              status: status,
              entries: [
                AniListAnimeListEntry(
                  id: i + 1,
                  status: status,
                  progress: 1,
                  mediaItem: _result('saved-$i').copyWith(
                    externalIds: {
                      'anilist_type': 'MANGA',
                      'anilist': '${i + 1}',
                    },
                  ),
                ),
              ],
            ),
        ],
      );
      await _pumpDiscovery(
        tester,
        const Size(1200, 1100),
        repository: _DiscoveryCatalogRepository(count: 7),
        manga: library,
      );
      expect(find.text('Reading'), findsNothing);
      await tester.tap(find.text('Manga').first);
      await tester.pumpAndSettle();
      final cards = tester.widgetList<MediaPosterCard>(
        find.byType(MediaPosterCard),
      );
      expect(cards.map((c) => c.statusBadgeLabel), [
        null,
        'Reading',
        'Planning',
        'Completed',
        'Dropped',
        'Paused',
        'Rereading',
      ]);
      final card = find.byKey(const ValueKey('anilist:manga:1'));
      final badge = find.descendant(of: card, matching: find.text('Reading'));
      expect(
        tester.getTopLeft(badge).dy - tester.getTopLeft(card).dy,
        lessThan(20),
      );
      expect(
        tester.getTopLeft(badge).dx - tester.getTopLeft(card).dx,
        lessThan(20),
      );
      await tester.tap(find.text('Anime').first);
      await tester.pumpAndSettle();
      expect(find.text('Reading'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a thousand results build only cards near the viewport', (
    tester,
  ) async {
    await _pumpDiscovery(
      tester,
      const Size(1280, 800),
      repository: _DiscoveryCatalogRepository(count: 1000),
    );
    expect(find.byType(MediaPosterCard).evaluate().length, lessThan(100));
    await tester.drag(
      find.byKey(const ValueKey('discovery-page-scroll-view')),
      const Offset(0, -2500),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MediaPosterCard).evaluate().length, lessThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Discovery offers a previous title and retries only on tap', (
    tester,
  ) async {
    final repository = _ControlledDiscoveryRepository();
    await _pumpDiscovery(tester, const Size(420, 860), repository: repository);
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'Ttile 2');
    await tester.pump(const Duration(milliseconds: 361));
    repository.pending['Ttile 2']!.complete([]);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'Ttile 2');
    expect(repository.queries, [('Ttile 2', 'Trending', 'anime')]);
    await tester.tap(find.text('Did you mean “Title 2”?'));
    await tester.pump();
    expect(repository.queries, [
      ('Ttile 2', 'Trending', 'anime'),
      ('Title 2', 'Trending', 'anime'),
    ]);
    repository.pending['Title 2']!.complete([_result('Title 2')]);
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discovery-correction')), findsNothing);
    expect(find.byType(MediaPosterCard), findsOneWidget);
    expect(repository.queries.length, 2);
  });

  testWidgets(
    'Discovery ranks provider results and hides corrections for pasted links',
    (tester) async {
      final repository = _ControlledDiscoveryRepository();
      await _pumpDiscovery(
        tester,
        const Size(1280, 800),
        repository: repository,
      );
      final field = find.byType(TextField).first;
      await tester.enterText(field, 'Bule Box');
      await tester.pump(const Duration(milliseconds: 361));
      repository.pending['Bule Box']!.complete([
        _result('Other'),
        _result('Blue Box'),
      ]);
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
            .map((card) => card.item.title),
        ['Blue Box', 'Other'],
      );
      expect(find.text('Did you mean “Blue Box”?'), findsOneWidget);
      for (final link in [
        'https://mirushin.emp0ry.com/open?code=SAMPLE',
        'mirushin://watch-party/join?code=SAMPLE',
        'https://example.invalid/join?room=sample&token=SAMPLE',
      ]) {
        await tester.enterText(field, link);
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const ValueKey('discovery-correction')),
          findsNothing,
        );
      }
      expect(repository.queries.length, 1);
    },
  );

  testWidgets(
    'Discovery suggestions respect the library kind and safety policy',
    (tester) async {
      final repository = _ControlledDiscoveryRepository();
      final manga = TrackerLocalAnimeLibrary(
        canonical: true,
        pendingMutations: const [],
        folders: [
          AniListAnimeListFolder(
            name: 'Reading',
            status: AniListListStatus.current,
            entries: [
              for (final (id, title, adult) in [
                (1, 'Наруто', false),
                (2, 'Hidden', true),
              ])
                AniListAnimeListEntry(
                  id: id,
                  status: AniListListStatus.current,
                  progress: 1,
                  mediaItem: _result(title).copyWith(
                    externalIds: {
                      'anilist_type': 'MANGA',
                      'anilist_is_adult': '$adult',
                    },
                  ),
                ),
            ],
          ),
        ],
      );
      await _pumpDiscovery(
        tester,
        const Size(1280, 800),
        repository: repository,
        manga: manga,
      );
      Future<void> search(String text) async {
        await tester.enterText(find.byType(TextField).first, text);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 361));
        repository.pending[text]!.complete([]);
        await tester.pumpAndSettle();
      }

      await search('Нарута');
      expect(find.byKey(const ValueKey('discovery-correction')), findsNothing);
      await tester.tap(find.text('Manga').first);
      await tester.pumpAndSettle();
      await search('Нарута');
      expect(find.text('Did you mean “Наруто”?'), findsOneWidget);
      await search('HidDenx');
      expect(find.byKey(const ValueKey('discovery-correction')), findsNothing);
    },
  );

  testWidgets('an old search error cannot replace newer results', (
    tester,
  ) async {
    final repository = _ControlledDiscoveryRepository();
    await _pumpDiscovery(tester, const Size(1280, 800), repository: repository);
    final input = find.byType(TextField).first;
    await tester.enterText(input, 'old');
    await tester.pump(const Duration(milliseconds: 361));
    await tester.enterText(input, 'new');
    await tester.pump(const Duration(milliseconds: 361));
    repository.pending['new']!.complete([_result('new')]);
    await tester.pumpAndSettle();
    repository.pending['old']!.completeError(StateError('stale failure'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
          .map((card) => card.item.title),
      contains('new'),
    );
    expect(find.text('Discovery is offline'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Discovery adds wide columns without changing smaller grid counts',
    (WidgetTester tester) async {
      final _DiscoveryCatalogRepository repository =
          _DiscoveryCatalogRepository();
      await _pumpDiscovery(
        tester,
        const Size(1600, 1000),
        repository: repository,
      );
      expect(_gridColumns(tester), 8);
      expect(repository.lastPageSize, 32);

      tester.view.physicalSize = const Size(1360, 1000);
      await tester.pumpAndSettle();
      expect(_gridColumns(tester), 7);
      expect(repository.lastPageSize, 28);

      tester.view.physicalSize = const Size(1280, 1000);
      await tester.pumpAndSettle();
      expect(_gridColumns(tester), 6);
      expect(repository.lastPageSize, 24);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(_gridColumns(tester), 2);
      expect(repository.lastPageSize, 8);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Discovery uses one lazy sliver viewport with hover overflow', (
    WidgetTester tester,
  ) async {
    await _pumpDiscovery(tester, const Size(1600, 1000));

    expect(find.byType(SliverGrid), findsOneWidget);
    expect(find.byType(GridView), findsNothing);
    final stars = find.byIcon(Icons.star_rounded);
    expect(stars, findsWidgets);
    expect(
      tester.widgetList<Icon>(stars).map((icon) => icon.color),
      everyElement(AppColors.warning),
    );
    expect(
      tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey<String>('discovery-page-scroll-view')),
          )
          .clipBehavior,
      Clip.none,
    );
  });

  testWidgets(
    'Discovery keeps media tabs and browse actions together on desktop',
    (tester) async {
      await _pumpDiscovery(tester, const Size(1600, 1000));
      final Rect anime = tester.getRect(find.text('Anime').first);
      final Rect manga = tester.getRect(find.text('Manga').first);
      final Finder menu = find.byKey(const ValueKey('discovery-browse-menu'));
      final Finder filterButton = find.byKey(
        const ValueKey('discovery-filters-button'),
      );
      final Rect filters = tester.getRect(filterButton);
      expect(tester.widget(filterButton), isA<OutlinedButton>());
      final ThemeData theme = Theme.of(tester.element(filterButton));
      expect(
        theme.outlinedButtonTheme.style?.backgroundColor?.resolve({}),
        theme.colorScheme.surfaceContainerHigh,
      );
      expect(
        theme.chipTheme.backgroundColor,
        theme.colorScheme.surfaceContainerHigh,
      );
      expect(
        theme.filledButtonTheme.style?.textStyle?.resolve({})?.fontWeight,
        FontWeight.bold,
      );
      expect(manga.left, greaterThan(anime.right));
      expect(tester.getRect(menu).left, greaterThan(manga.right));
      expect(filters.center.dy, closeTo(manga.center.dy, 2));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Popular'),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: menu, matching: find.text('Popular')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Discovery hides tag controls until expanded and keeps selection',
    (tester) async {
      await _pumpDiscovery(
        tester,
        const Size(1280, 900),
        filterClient: _TagFilterClient(),
      );
      final filters = find.byKey(
        const ValueKey<String>('discovery-filters-button'),
      );
      final tags = find.text('Tags');
      final category = find.text('Action');
      final search = find.widgetWithText(TextField, 'Search tags');
      final tag = find.widgetWithText(IncludeExcludeFilterChip, 'Swordplay');

      Future<void> scrollTo(Finder target) => tester.scrollUntilVisible(
        target.hitTestable(),
        160,
        scrollable: find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(Scrollable),
            )
            .first,
      );

      await tester.tap(filters);
      await tester.pumpAndSettle();
      await scrollTo(tags);
      expect(search, findsNothing);
      expect(category, findsNothing);

      await tester.tap(tags);
      await tester.pumpAndSettle();
      await scrollTo(category);
      expect(search, findsOneWidget);
      expect(tag, findsNothing);
      await tester.tap(category);
      await tester.pumpAndSettle();
      await scrollTo(tag);
      await tester.tap(tag);
      await tester.pumpAndSettle();
      expect(
        tester.widget<IncludeExcludeFilterChip>(tag).state,
        IncludeExcludeState.included,
      );

      await tester.ensureVisible(tags);
      await tester.pumpAndSettle();
      await tester.tap(tags);
      await tester.pumpAndSettle();
      expect(search, findsNothing);
      expect(category, findsNothing);
      await tester.tap(tags);
      await tester.pumpAndSettle();
      await scrollTo(tag);
      expect(
        tester.widget<IncludeExcludeFilterChip>(tag).state,
        IncludeExcludeState.included,
      );

      final apply = find.text('Apply');
      await scrollTo(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(find.text('Filters (active)'), findsOneWidget);

      await tester.tap(filters);
      await tester.pumpAndSettle();
      await scrollTo(tags);
      expect(category, findsNothing);
      await tester.tap(tags);
      await tester.pumpAndSettle();
      await scrollTo(tag);
      expect(
        tester.widget<IncludeExcludeFilterChip>(tag).state,
        IncludeExcludeState.included,
      );
    },
  );
}

Future<void> _pumpDiscovery(
  WidgetTester tester,
  Size size, {
  CatalogRepository? repository,
  AniListApiClient? filterClient,
  TrackerLocalAnimeLibrary? manga,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeCatalogRepositoryProvider.overrideWithValue(
          repository ?? _DiscoveryCatalogRepository(),
        ),
        anilistAnimeListProvider.overrideWith(_EmptyAniListLibrary.new),
        trackerLocalAnimeLibraryProvider.overrideWith(
          (_) async =>
              const TrackerLocalAnimeLibrary(folders: [], pendingMutations: []),
        ),
        if (manga != null) ...[
          trackerLocalMangaLibraryProvider.overrideWith((ref) async => manga),
          anilistMangaListProvider.overrideWith((ref) async => []),
        ],
        if (filterClient != null)
          aniListProfileClientProvider.overrideWithValue(filterClient),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        theme: EditorialTheme.fromLegacy(AppTheme.dark()),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const Scaffold(body: DiscoveryPage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

int _gridColumns(WidgetTester tester) {
  return (_discoveryGrid(tester).gridDelegate
          as SliverGridDelegateWithFixedCrossAxisCount)
      .crossAxisCount;
}

SliverGrid _discoveryGrid(WidgetTester tester) => tester.widget<SliverGrid>(
  find.byKey(const ValueKey<String>('discovery-grid')),
);

class _EmptyAniListLibrary extends AniListLibraryNotifier {
  @override
  Future<List<AniListAnimeListFolder>> build() async =>
      const <AniListAnimeListFolder>[];
}

class _TagFilterClient extends AniListApiClient {
  @override
  Future<List<String>> fetchGenres() async => const ['Drama'];

  @override
  Future<List<AniListMediaTagInfo>> fetchMediaTags() async => const [
    AniListMediaTagInfo(
      name: 'Swordplay',
      category: 'Theme-Action',
      isAdult: false,
    ),
  ];
}

class _DiscoveryCatalogRepository implements CatalogRepository {
  _DiscoveryCatalogRepository({this.count});
  final int? count;
  int? lastPageSize;

  @override
  CatalogMode get mode => CatalogMode.anilist;

  @override
  Future<BoardRails> boardRails() async => BoardRails.empty();

  @override
  Future<BoardRails> boardShelves() async => BoardRails.empty();

  @override
  Future<List<CalendarItem>> calendar({
    required DateTime from,
    required DateTime to,
  }) async => const <CalendarItem>[];

  @override
  Future<MediaItem?> details(String id) async => null;

  @override
  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  }) async {
    lastPageSize = pageSize;
    if (page != 1) return const <MediaItem>[];
    return List<MediaItem>.generate(
      count ?? pageSize,
      (int index) => MediaItem(
        id: anilistKind == 'manga' ? 'anilist:manga:$index' : 'anilist:$index',
        title: 'Title $index',
        originalTitle: 'Title $index',
        overview: '',
        type: anilistKind == 'manga' ? MediaType.manga : MediaType.anime,
        year: 2026,
        posterUrl: '',
        backdropUrl: '',
        rating: 8,
        genres: const <String>[],
        sourceProvider: 'AniList',
        externalIds: <String, String>{
          'anilist': '$index',
          'anilist_is_adult': 'false',
        },
        statusLabel: 'FINISHED',
      ),
      growable: false,
    );
  }
}

MediaItem _result(String title) => MediaItem(
  id: 'anilist:$title',
  title: title,
  originalTitle: title,
  overview: '',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 0,
  genres: [],
  sourceProvider: 'AniList',
  externalIds: {'anilist_is_adult': 'false'},
  statusLabel: '',
);

class _ControlledDiscoveryRepository extends _DiscoveryCatalogRepository {
  final queries = <(String, String, String?)>[];
  final pending = <String, Completer<List<MediaItem>>>{};
  @override
  Future<List<MediaItem>> discover({
    required String search,
    required MediaType? type,
    required String filter,
    required int page,
    int pageSize = 20,
    String? anilistKind,
    CatalogRequestContext? context,
  }) {
    if (search.isEmpty) {
      return super.discover(
        search: search,
        type: type,
        filter: filter,
        page: page,
        pageSize: pageSize,
        anilistKind: anilistKind,
        context: context,
      );
    }
    queries.add((search, filter, anilistKind));
    return (pending[search] = Completer<List<MediaItem>>()).future;
  }
}
