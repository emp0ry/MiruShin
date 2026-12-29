import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/downloads/presentation/offline_title_page.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/library/presentation/library_page.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

DownloadedEpisode _download(
  String id,
  String title,
  DownloadKind kind, {
  int number = 1,
  String rating = 'general',
}) => DownloadedEpisode.fromJson({
  'id': '$id-$number',
  'mediaId': id,
  'media': {
    'id': id,
    'type': kind == DownloadKind.manga ? 'manga' : 'anime',
    'title': title,
    'externalIds': {'addon_source_ratings': rating},
  },
  'kind': kind.name,
  'addonId': 'network:fixture',
  'episodeNumber': number,
  'status': 'completed',
});

final _chapters = [
  _download('addon:book', 'Offline book', DownloadKind.manga),
  _download('addon:book', 'Offline book', DownloadKind.manga, number: 2),
];
final _videos = [
  _download('addon:show', 'Offline show', DownloadKind.hls),
  _download('addon:anime', 'Offline anime', DownloadKind.dash),
  _download('tmdb:1', 'Offline movie', DownloadKind.mp4),
];

class _Downloads extends DownloadController {
  _Downloads(this.items);
  final List<DownloadedEpisode> items;
  @override
  List<DownloadedEpisode> build() => items;

  void replace(List<DownloadedEpisode> downloads) => state = downloads;
}

class _Library extends LocalLibraryController {
  @override
  List<LibraryItem> build() => [];
}

Future<void> _openLibrary(
  WidgetTester tester,
  _Downloads downloads, {
  bool populated = false,
  bool failManga = false,
}) async {
  SharedPreferences.setMockInitialValues({'settings.appLanguage': 'en'});
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: LibraryPage()),
      ),
      GoRoute(
        path: AppRoutes.offlineTitle,
        builder: (_, state) => Scaffold(
          body: OfflineTitlePage(mediaId: state.pathParameters['id']!),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  TrackerLocalAnimeLibrary library({required bool manga}) =>
      TrackerLocalAnimeLibrary(
        canonical: true,
        pendingMutations: const [],
        folders: [
          if (populated)
            AniListAnimeListFolder(
              name: 'Current',
              status: AniListListStatus.current,
              entries: [
                AniListAnimeListEntry(
                  id: 1,
                  status: AniListListStatus.current,
                  progress: 0,
                  mediaItem: MediaItem.fromJson({
                    'id': manga ? 'anilist:manga:1' : 'anilist:2',
                    'type': manga ? 'manga' : 'anime',
                    'sourceProvider': manga ? 'AniList Manga' : 'AniList',
                    'title': 'On my list',
                    'externalIds': {
                      'anilist': manga ? '1' : '2',
                      'anilist_type': manga ? 'MANGA' : 'ANIME',
                      'anilist_is_adult': 'false',
                    },
                  }),
                ),
              ],
            ),
        ],
      );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => downloads),
        localLibraryProvider.overrideWith(_Library.new),
        readerRepositoryProvider.overrideWithValue(null),
        mediaDetailsProvider.overrideWith((ref, id) async => null),
        mediaEpisodeProgressProvider.overrideWith(
          (ref, id) => Stream.value({}),
        ),
        trackerLocalAnimeLibraryProvider.overrideWith(
          (ref) async => library(manga: false),
        ),
        trackerLocalMangaLibraryProvider.overrideWith((ref) async {
          if (failManga) throw StateError('Unavailable');
          return library(manga: true);
        }),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.dark(),
        localizationsDelegates: const [LibraryTestLabels()],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  if (!offlineDownloadsAvailable) {
    testWidgets('web library excludes offline titles and controls', (
      tester,
    ) async {
      await _openLibrary(
        tester,
        _Downloads([..._videos, ..._chapters]),
        populated: true,
      );
      expect(find.textContaining('Downloaded'), findsNothing);
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Downloaded'), findsNothing);
    });
    return;
  }

  test('TMDB, anime and manga exclude unavailable sources before grouping', () {
    final downloads = _Downloads([
      ..._chapters,
      ..._videos,
      _download(
        'addon:book',
        'Hidden chapter',
        DownloadKind.manga,
        number: 3,
        rating: 'prohibited',
      ),
      _download(
        'addon:hidden',
        'Hidden show',
        DownloadKind.mp4,
        rating: 'prohibited',
      ),
    ]);
    final container = ProviderContainer(
      overrides: [
        downloadsProvider.overrideWith(() => downloads),
        metadataContentPolicyProvider.overrideWithValue(
          ContentSafetyPolicy.current,
        ),
      ],
    );
    addTearDown(container.dispose);
    List<DownloadedTitle> titles(CatalogMode catalog, {bool manga = false}) =>
        container.read(
          downloadedTitlesProvider((catalog: catalog, manga: manga)),
        );
    expect(titles(CatalogMode.tmdb).single.mediaId, 'tmdb:1');
    expect(
      titles(CatalogMode.anilist).map((title) => title.mediaId),
      unorderedEquals(['addon:show', 'addon:anime']),
    );
    final book = titles(CatalogMode.anilist, manga: true).single;
    expect(book.mediaId, 'addon:book');
    expect(book.completedCount, 2);
  });

  testWidgets('hidden-only manga never opens a downloads tab', (tester) async {
    final hidden = _download(
      'addon:hidden',
      'Hidden book',
      DownloadKind.manga,
      rating: 'prohibited',
    );
    await _openLibrary(tester, _Downloads([hidden, ..._videos]));
    expect(find.text('Manga'), findsNothing);
    expect(find.text('Hidden book'), findsNothing);
    expect(find.text('Offline anime'), findsOneWidget);
  });

  testWidgets('each library tab counts and displays its own titles', (
    tester,
  ) async {
    final downloads = _Downloads([..._videos, ..._chapters]);
    await _openLibrary(tester, downloads, populated: true);

    expect(find.text('Watching  1'), findsOneWidget);
    await tester.tap(find.text('Downloaded  2'));
    await tester.pumpAndSettle();
    expect(find.text('Offline show'), findsOneWidget);
    expect(find.text('Offline anime'), findsOneWidget);
    expect(find.text('Offline movie'), findsNothing);
    expect(find.text('Offline book'), findsNothing);
    expect(find.text('Auto-delete watched episodes'), findsOneWidget);

    await tester.tap(find.text('Manga'));
    await tester.pumpAndSettle();
    expect(find.text('Reading  1'), findsOneWidget);
    await tester.tap(find.text('Downloaded  1'));
    await tester.pumpAndSettle();
    expect(find.text('Offline book'), findsOneWidget);
    expect(find.text('Offline show'), findsNothing);
    expect(find.text('Offline anime'), findsNothing);
    expect(find.text('Auto-delete watched episodes'), findsNothing);

    downloads.replace(_videos);
    await tester.pumpAndSettle();
    expect(find.text('Downloaded  0'), findsOneWidget);
    expect(
      find.text('Download chapters from a title to read them offline.'),
      findsOneWidget,
    );
    expect(find.text('Auto-delete watched episodes'), findsNothing);
  });

  testWidgets(
    'downloaded manga opens its offline chapters without a tracker entry',
    (tester) async {
      await _openLibrary(
        tester,
        _Downloads([
          _chapters.first,
          _chapters.last.copyWith(
            episodeData: {'networkNumber': 1.5},
            episodeTitle: 'Bonus — Russian',
          ),
        ]),
      );
      expect(find.text('Offline book'), findsOneWidget);
      await tester.tap(find.text('All  0'));
      await tester.pumpAndSettle();
      expect(find.text('Library is empty'), findsOneWidget);
      await tester.tap(find.text('Downloaded  1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline book'));
      await tester.pumpAndSettle();
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(find.text('Chapter 1.5'), findsOneWidget);
      expect(find.text('Bonus — Russian'), findsOneWidget);
      expect(find.text('Read downloaded chapters offline.'), findsOneWidget);
    },
  );

  testWidgets('offline library keeps local titles and retry accessible', (
    tester,
  ) async {
    await _openLibrary(
      tester,
      _Downloads([..._videos, ..._chapters]),
      failManga: true,
    );
    expect(find.text('Offline anime'), findsOneWidget);
    await tester.tap(find.text('Manga'));
    await tester.pumpAndSettle();
    expect(find.text('Offline book'), findsOneWidget);
    await tester.tap(find.text('All  0'));
    await tester.pumpAndSettle();
    expect(find.text('Local Library is unavailable'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });
}
