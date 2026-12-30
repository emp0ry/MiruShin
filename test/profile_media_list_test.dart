import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_colors.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/media_poster_card.dart';
import 'package:mirushin/features/profile/application/anilist_profile_provider.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';
import 'package:mirushin/features/tracking/data/anilist_api_client.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

void main() {
  if (!kIsWeb) setUpAll(() async => AppLocalizations.load(const Locale('en')));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'public lists share search, filters, and sorting with Favourites',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final anime = _entry(1, 'Zebra', genre: 'Drama', aliases: ['Alternate']);
      final action = _entry(2, 'Aster', genre: 'Action');
      final completed = AniListAnimeListFolder(
        name: 'Completed',
        status: AniListListStatus.completed,
        entries: [
          anime,
          _entry(3, 'Hidden', genre: 'Horror', private: true),
        ],
      );
      final custom = AniListAnimeListFolder(
        name: 'Weekend',
        status: null,
        entries: [anime, action],
      );
      final client = _ListClient()..folders = [completed, custom];
      await _pumpPage(tester, client, anime: true);

      List<String> titles() => tester
          .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
          .map((card) => card.item.title)
          .toList();
      expect(client.requests, [(42, 'ANIME')]);
      expect(titles(), ['Zebra', 'Aster']);
      final ratings = find.byIcon(Icons.star_rounded);
      expect(ratings, findsNWidgets(2));
      expect(
        tester.widgetList<Icon>(ratings).map((icon) => icon.color),
        everyElement(AppColors.warning),
      );
      final completedChip = find.widgetWithText(ChoiceChip, 'Completed · 1');
      await tester.tap(completedChip);
      await tester.pumpAndSettle();
      expect(titles(), ['Zebra']);

      client.folders = [custom, completed];
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(completedChip).selected, isTrue);
      expect(titles(), ['Zebra']);

      await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title A–Z'));
      await tester.pumpAndSettle();
      expect(titles(), ['Aster', 'Zebra']);

      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilterChip, 'Horror'), findsNothing);
      await tester.tap(find.widgetWithText(FilterChip, 'Drama'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['Zebra']);

      final search = find.byType(TextField);
      await tester.enterText(search, 'alternate');
      await tester.pumpAndSettle();
      expect(titles(), ['Zebra']);
      await tester.tap(find.text('Zebra'));
      await tester.pumpAndSettle();
      expect(find.text('Opened anilist:1'), findsOneWidget);
      GoRouter.of(tester.element(find.text('Opened anilist:1'))).pop();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, 'alternate');

      await tester.enterText(search, 'missing');
      await tester.pumpAndSettle();
      expect(find.text('No results'), findsOneWidget);
      await tester.tap(find.text('Clear search and filters'));
      await tester.pumpAndSettle();
      expect(titles(), ['Aster', 'Zebra']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'public manga sorts by the owner and filters list status and progress',
    (tester) async {
      final complete = _entry(
        1,
        'Complete',
        genre: 'Drama',
        manga: true,
      ).copyWith(progress: 8, score: 7);
      final reading = _entry(
        2,
        'Ongoing',
        genre: 'Drama',
        manga: true,
      ).copyWith(status: AniListListStatus.current, progress: 3, score: 9);
      final client = _ListClient()
        ..folders = [
          AniListAnimeListFolder(
            name: 'All manga',
            status: null,
            entries: [complete, reading],
          ),
        ];
      await _pumpPage(tester, client, anime: false);
      List<String> titles() => tester
          .widgetList<MediaPosterCard>(find.byType(MediaPosterCard))
          .map((card) => card.item.title)
          .toList();
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Score ↓'));
      await tester.pumpAndSettle();
      expect(titles(), ['Ongoing', 'Complete']);
      await tester.tap(find.byTooltip('Sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Progress ↓'));
      await tester.pumpAndSettle();
      expect(titles(), ['Complete', 'Ongoing']);
      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, 'Reading'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['Ongoing']);
      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear all'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(titles(), ['Complete', 'Ongoing']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide manga list retries and keeps an empty library usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1250, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _ListClient()..fail = true;
    await _pumpPage(tester, client, anime: false);

    expect(client.requests, everyElement((42, 'MANGA')));
    expect(find.text('Manga List'), findsOneWidget);
    expect(find.text('Could not load the list'), findsOneWidget);
    client.fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No public titles'), findsOneWidget);
    expect(find.byTooltip('Refresh'), findsOneWidget);

    client.folders = [
      AniListAnimeListFolder(
        name: 'Reading',
        status: null,
        entries: [_entry(4, 'Manga title', genre: 'Drama', manga: true)],
      ),
    ];
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Manga title'), findsOneWidget);
    final chipCenter = tester.getCenter(find.widgetWithText(ChoiceChip, 'All'));
    final searchCenter = tester.getCenter(find.byType(TextField));
    expect(chipCenter.dy, closeTo(searchCenter.dy, 1));
    expect(chipCenter.dx, lessThan(searchCenter.dx));
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpPage(
  WidgetTester tester,
  _ListClient client, {
  required bool anime,
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) =>
            Scaffold(body: ProfileMediaListPage(userId: 42, anime: anime)),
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
      retry: (_, _) => null,
      overrides: [aniListProfileClientProvider.overrideWithValue(client)],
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
}

AniListAnimeListEntry _entry(
  int id,
  String title, {
  required String genre,
  List<String> aliases = const [],
  bool private = false,
  bool manga = false,
}) => AniListAnimeListEntry(
  id: id,
  status: AniListListStatus.completed,
  progress: 1,
  private: private,
  mediaItem: MediaItem(
    id: manga ? 'anilist:manga:$id' : 'anilist:$id',
    title: title,
    originalTitle: title,
    type: manga ? MediaType.manga : MediaType.anime,
    overview: '',
    year: 2025,
    posterUrl: '',
    backdropUrl: '',
    rating: 8,
    genres: [genre],
    sourceProvider: 'AniList',
    externalIds: {'anilist': '$id'},
    statusLabel: 'FINISHED',
    aliases: aliases,
  ),
);

class _ListClient extends AniListApiClient {
  List<AniListAnimeListFolder> folders = [];
  bool fail = false;
  final requests = <(int?, String)>[];

  @override
  Future<List<AniListAnimeListFolder>> fetchMediaListCollection({
    int? userId,
    required String type,
    List<String>? sort,
    List<String>? statusIn,
  }) async {
    requests.add((userId, type));
    if (fail) throw StateError('AniList unavailable');
    return folders;
  }
}
