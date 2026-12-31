import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/core/widgets/metadata_chip.dart';
import 'package:mirushin/features/catalog/application/catalog_library.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/library/domain/library_import.dart';
import 'package:mirushin/features/library/presentation/library_import_flow.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/application/watch_order_provider.dart';
import 'package:mirushin/features/media_details/domain/watch_order.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget app(Widget child) => MaterialApp(
  theme: AppTheme.dark(),
  locale: const Locale('en'),
  localizationsDelegates: const [AppLocalizations.delegate],
  home: Scaffold(body: child),
);

void main() {
  setUpAll(() => AppLocalizations.load(const Locale('en')));

  test(
    'personal statuses distinguish the medium and preserve tracker values',
    () {
      for (final (status, anime, manga) in [
        (AniListListStatus.current, 'Watching', 'Reading'),
        (AniListListStatus.planning, 'Planning', 'Planning'),
        (AniListListStatus.completed, 'Completed', 'Completed'),
        (AniListListStatus.paused, 'Paused', 'Paused'),
        (AniListListStatus.dropped, 'Dropped', 'Dropped'),
        (AniListListStatus.repeating, 'Rewatching', 'Rereading'),
      ]) {
        expect(status.labelFor(manga: false), anime);
        expect(status.labelFor(manga: true), manga);
        expect(
          status.combinedLabel((key) => key),
          anime == manga ? anime : '$anime / $manga',
        );
        expect(
          AniListListStatusLabel.tryFromGraphQl(status.graphQlValue),
          status,
        );
      }
      expect(AniListListStatusLabel.tryFromGraphQl('FINISHED'), isNull);
      const custom = AniListAnimeListFolder(
        name: 'My picks',
        status: null,
        entries: [],
      );
      expect(custom.labelFor(manga: true), 'My picks');
    },
  );

  testWidgets(
    'import previews use Rewatching and Rereading with the right units',
    (tester) async {
      final preview = LibraryImportFile.parse(
        utf8.encode('''[
      {"target_id":9,"target_type":"Anime","target_title":"Anime","episodes":2,"status":"rewatching"},
      {"target_id":9,"target_type":"Manga","target_title":"Manga","chapters":4,"status":"rereading"}
    ]'''),
      );
      await tester.pumpWidget(
        app(
          Column(
            children: [
              for (final entry in preview.entries)
                LibraryImportPreviewRow(entry),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Rewatching · Episodes 2'), findsOneWidget);
      expect(find.text('Rereading · Chapters 4'), findsOneWidget);
      expect(find.textContaining('Repeating'), findsNothing);
    },
  );

  for (final manga in [false, true]) {
    final kind = manga ? 'manga' : 'anime';
    testWidgets(
      '$kind details separate personal Completed from release Finished',
      (tester) async {
        SharedPreferences.setMockInitialValues({'catalog.mode': 'anilist'});
        tester.view.physicalSize = const Size(1200, 1300);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final item = MediaItem.fromJson({
          'id': manga ? 'anilist:manga:21' : 'anilist:21',
          'type': kind,
          'title': 'Example',
          'statusLabel': 'FINISHED',
          'sourceProvider': 'AniList',
          'externalIds': {
            'anilist': '21',
            'anilist_type': kind.toUpperCase(),
            'anilist_is_adult': 'false',
          },
        });
        const completed = AniListListStatus.completed;
        final folders = [
          AniListAnimeListFolder(
            name: 'Provider name',
            status: completed,
            entries: [
              AniListAnimeListEntry(
                id: 1,
                status: completed,
                progress: 12,
                mediaItem: item,
              ),
            ],
          ),
        ];
        final library = manga
            ? CatalogLibrary(manga: folders)
            : CatalogLibrary(anime: folders);
        expect(library.lookup(item).status, 'Completed');
        const empty = TrackerLocalAnimeLibrary(
          folders: [],
          pendingMutations: [],
        );
        final database = CanonicalLibraryDatabase(NativeDatabase.memory());
        addTearDown(database.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              canonicalLibraryDatabaseProvider.overrideWithValue(database),
              mediaDetailsProvider.overrideWith((ref, id) async => item),
              titleConnectionsProvider.overrideWith((ref, key) async => null),
              watchOrderProvider(
                21,
              ).overrideWith((ref) async => const WatchOrder()),
              trackerAnimeListProvider.overrideWith(
                (ref) async => manga ? [] : folders,
              ),
              trackerMangaListProvider.overrideWith(
                (ref) async => manga ? folders : [],
              ),
              trackerLocalAnimeLibraryProvider.overrideWith(
                (ref) async => empty,
              ),
              trackerLocalMangaLibraryProvider.overrideWith(
                (ref) async => empty,
              ),
            ],
            child: app(MediaDetailsPage(id: item.id, initialItem: item)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(MetadataChip, 'Completed'), findsOneWidget);
        expect(find.text('Finished'), findsOneWidget);
        if (manga) {
          expect(find.text('Completed · Chapters read: 12'), findsOneWidget);
        }
        // Let Drift release watched queries before closing the in-memory database.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }
}
