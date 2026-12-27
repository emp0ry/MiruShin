import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_shelf.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/addons/presentation/chapter_picker_list.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_translation_picker.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [
    NetworkAddon(
      key: 'book',
      url: Uri.parse('https://demo.invalid/manifest.json'),
      allowLocal: false,
      rawManifest: {
        'id': 'qa.book',
        'version': '1.0.0',
        'name': 'Extended books',
        'types': ['manga'],
        'resources': ['catalog', 'meta'],
        'catalogs': [],
      },
      rawCapabilities: {
        'namespace': 'org.mirushin.addon',
        'version': 1,
        'classification': 'general',
        'capabilities': {'reader': 1},
        'catalogs': [
          {
            'id': 'demo',
            'type': 'manga',
            'name': 'Library',
            'extra': [
              {'name': 'search'},
            ],
          },
        ],
      },
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  const item = MediaItem(
    id: 'anilist:77',
    title: 'Paper Moon',
    originalTitle: 'Paper Moon',
    overview: '',
    type: MediaType.manga,
    year: 2022,
    posterUrl: '',
    backdropUrl: '',
    rating: 8,
    genres: [],
    sourceProvider: 'AniList',
    statusLabel: 'FINISHED',
    externalIds: {
      'anilist': '77',
      'anilist_type': 'MANGA',
      'anilist_is_adult': 'false',
    },
  );
  test('a conflicting AniList id excludes a shared MAL match', () {
    final withMal = item.copyWith(
      externalIds: {...item.externalIds, 'mal': '10'},
    );
    final conflicting = MediaItem.fromJson({
      ...item.toJson(),
      'id': 'anilist:88',
      'externalIds': {'anilist': '88', 'mal': '10', 'anilist_type': 'MANGA'},
    });
    expect(
      chapterTrackerEntry(withMal, [
        AniListAnimeListFolder(
          name: 'Reading',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 88,
              status: AniListListStatus.current,
              progress: 9,
              mediaItem: conflicting,
            ),
          ],
        ),
      ]),
      isNull,
    );
  });
  Future<void> openSource(
    WidgetTester t, {
    List<AddonJson>? translations,
  }) async {
    SharedPreferences.setMockInitialValues({});
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(480, 820);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const book = {
      'id': 'one',
      'name': 'Paper Moon · English',
      'type': 'manga',
      'classification': 'general',
      'externalIds': {'anilist': '77'},
    };
    var chapterAttempts = 0;
    final transport = AddonTransport(
      fetch:
          (
            uri, {
            required allowLocal,
            required cancellation,
            required maxBytes,
            required accept,
          }) async {
            final p = uri.path;
            if (p.contains('/chapters/') && chapterAttempts++ == 0) {
              throw const AddonException('Temporary failure');
            }
            if (p.endsWith('.png')) {
              return AddonPayload(
                base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
                ),
                contentType: 'image/png',
              );
            }
            final data = p.contains('/catalog/')
                ? {
                    'metas': [book],
                  }
                : p.contains('/meta/')
                ? {'meta': book}
                : p.contains('/chapters/')
                ? {
                    'chapters':
                        translations ??
                        [
                          for (int i = 1; i < 7; i++)
                            {
                              'id': 'c$i',
                              if (i <= 2) 'trackerChapter': i,
                              if (i >= 3) 'number': i == 3 ? 3 : i + 1,
                              'name': 'Chapter $i',
                              'classification': 'general',
                            },
                        ],
                  }
                : {
                    'pages': [
                      for (int i = 1; i <= 5; i++)
                        {'url': 'https://demo.invalid/$i.png'},
                    ],
                    'chapterId': uri.pathSegments.last.split('.').first,
                    'classification': 'general',
                  };
            return AddonPayload(
              Uint8List.fromList(utf8.encode(jsonEncode(data))),
            );
          },
    );
    addTearDown(transport.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          readerRepositoryProvider.overrideWithValue(null),
          trackerLocalMangaLibraryProvider.overrideWith(
            (_) async => const TrackerLocalAnimeLibrary(
              canonical: true,
              pendingMutations: [],
              folders: [
                AniListAnimeListFolder(
                  name: 'Reading',
                  status: AniListListStatus.current,
                  entries: [
                    AniListAnimeListEntry(
                      id: 77,
                      status: AniListListStatus.current,
                      progress: 1,
                      progressVolumes: 1,
                      mediaItem: item,
                    ),
                  ],
                ),
              ],
            ),
          ),
          universalAddonsProvider.overrideWith(_Source.new),
          addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
        ],
        child: MaterialApp(
          localizationsDelegates: const [AppLocalizations.delegate],
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          home: const LibraryAddonReadingSourcesPage(item: item),
        ),
      ),
    );
    await t.pumpAndSettle();
    final container = ProviderScope.containerOf(
      t.element(find.byType(LibraryAddonReadingSourcesPage)),
      listen: false,
    );
    expect(container.exists(legacyJsAddonsProvider), isFalse);
    await t.tap(find.text('Paper Moon · English'));
    await t.pumpAndSettle();
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(chapterAttempts, 2);
  }

  testWidgets('Find Sources opens Extended chapters and the reader', (t) async {
    await openSource(t);
    expect(find.byType(ReaderTranslationButton), findsNothing);
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Continue reading'), findsNothing);
    expect(t.getCenter(find.text('Continue Ch. 2')).dx, greaterThan(240));
    await t.tap(find.text('Continue Ch. 2'));
    await t.pumpAndSettle();
    expect(find.byType(AddonPageReader), findsOneWidget);
    final linked = t.widget<AddonPageReader>(find.byType(AddonPageReader));
    expect(linked.onFinish, isNotNull);
    expect(linked.autoFinish, isTrue);
    final route = ModalRoute.of(t.element(find.byType(AddonPageReader)));
    t.widget<AddonPageReader>(find.byType(AddonPageReader)).nextChapter!();
    await t.pumpAndSettle();
    expect(
      t.widget<AddonPageReader>(find.byType(AddonPageReader)).title,
      'Chapter 3',
    );
    expect(ModalRoute.of(t.element(find.byType(AddonPageReader))), same(route));
    expect(
      t.widget<AddonPageReader>(find.byType(AddonPageReader)).onFinish,
      isNull,
    );
    // Chapter 4 is missing. Do not offer a jump to 5 as the next chapter.
    final third = t.widget<AddonPageReader>(find.byType(AddonPageReader));
    expect(third.nextChapter, isNull);
    expect(third.previousChapter, isNotNull);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Chapter 2'), findsOneWidget);
  });

  testWidgets(
    'Extended translations preserve chapter identity and blocked boundaries',
    (t) async {
      AddonJson row(
        int n,
        String language, {
        String? team,
        bool blocked = false,
      }) => {
        'id': 'c$n$language',
        'name': '$language $n',
        'number': n,
        'trackerChapter': n,
        'language': language,
        'translation': ?team,
        'classification': blocked ? 'prohibited' : 'general',
      };
      await openSource(
        t,
        translations: [
          row(1, 'ru', team: 'Alpha'),
          row(1, 'en'),
          row(2, 'ru', team: 'Alpha'),
          row(2, 'en'),
          row(3, 'en'),
          row(3, 'fr', blocked: true),
          row(4, 'en'),
        ],
      );
      expect(find.text('4 chapters'), findsOneWidget);
      await t.tap(find.byIcon(Icons.close_rounded));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await t.tap(find.byType(ReaderTranslationButton));
      await t.pumpAndSettle();
      expect(find.text('French'), findsNothing);
      await t.tap(find.text('Russian'));
      await t.pumpAndSettle();
      expect(find.text('2 chapters'), findsOneWidget);
      await t.tap(find.text('Apply'));
      await t.pumpAndSettle();
      expect(find.text('en 1'), findsNothing);
      expect(find.text('ru 1'), findsOneWidget);
      await t.tap(find.text('ru 1'));
      await t.pumpAndSettle();
      AddonPageReader reader() =>
          t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader().title, 'ru 1');
      // Multiple editions of the same tracker number remain ambiguous even
      // when the active filter shows only one of them.
      expect(reader().onFinish, isNull);
      expect(reader().source!.chapters.map((c) => c.title), ['ru 1', 'ru 2']);
      reader().nextChapter!();
      await t.pumpAndSettle();
      expect(reader().title, 'ru 2');
      expect(reader().source!.index, 1);
      expect(reader().previousChapter, isNotNull);
      expect(reader().nextChapter, isNull);
      reader().source!.translations!.select((language: 'en', team: ''));
      await t.pumpAndSettle();
      expect(reader().title, 'en 2');
      expect(reader().source!.index, 1);
      expect(reader().source!.chapters.map((c) => c.title), [
        'en 1',
        'en 2',
        'en 3',
        'en 4',
      ]);
      reader().nextChapter!();
      await t.pumpAndSettle();
      expect(reader().title, 'en 3');
      expect(reader().nextChapter, isNull);
      // No Russian version of this chapter. Return to the filtered chapter
      // picker instead of silently starting another one.
      reader().source!.translations!.select((language: 'ru', team: 'Alpha'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsNothing);
      expect(find.text('ru 2'), findsOneWidget);
      expect(find.text('en 2'), findsNothing);
      expect(
        t
            .widget<ReaderTranslationButton>(
              find.byType(ReaderTranslationButton),
            )
            .current,
        (language: 'ru', team: 'Alpha'),
      );
    },
  );
}
