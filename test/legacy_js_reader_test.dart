import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/application/addon_capabilities.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/legacy_reader_policy.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/domain/legacy_js_parsers.dart';
import 'package:mirushin/features/addons/domain/legacy_js_reader.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_shelf.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/addons/presentation/legacy_js_reader_page.dart';
import 'package:mirushin/features/addons/presentation/source_selection_widgets.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/reader/reader_translation_picker.dart';
import 'package:mirushin/features/settings/application/mirushin_backup_service.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The chapter picker reads local progress. Keep these source fixtures
// independent of the browser's SQLite worker and its startup timeout.
final _emptyMangaLibrary = trackerLocalMangaLibraryProvider.overrideWith(
  (_) async => const TrackerLocalAnimeLibrary(
    canonical: true,
    folders: [],
    pendingMutations: [],
  ),
);

class _Strings extends LocalizationsDelegate<AppLocalizations> {
  const _Strings();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<AppLocalizations> load(Locale locale) async =>
      AppLocalizations(locale, const {}, const {});
  @override
  bool shouldReload(_Strings old) => false;
}

class _Installed extends LegacyJsAddonsController {
  _Installed(this.addon);
  final LegacyJsInstalledAddon addon;
  @override
  LegacyJsAddonsState build() =>
      LegacyJsAddonsState(loading: false, installed: [addon]);
}

class _ReaderRuntime extends LegacyJsRuntime {
  _ReaderRuntime() : super(store: LegacyJsAddonStore());
  @override
  Future<List<LegacyJsSearchResult>> searchResults({
    required LegacyJsInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<LegacyJsTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async => [
    LegacyJsSearchResult(
      addonId: addon.id,
      addonName: 'Demo',
      title: 'Found $keyword',
      image: '',
      href: 'demo',
      languageCode: languageCode,
      query: keyword,
      score: 1,
    ),
  ];

  @override
  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) async => pages
      ? {
          'paragraphs': ['Text $href'],
        }
      : [
          for (final i in ['one', 'two']) {'href': i, 'title': 'Chapter $i'},
        ];
}

class _NoNetwork extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [];
}

class _Catalog extends _ReaderRuntime {
  final searches = <String>[];
  int attempts = 0;
  @override
  Future<List<LegacyJsSearchResult>> searchResults({
    required LegacyJsInstalledAddon addon,
    required String keyword,
    required String languageCode,
    required List<LegacyJsTitleVariant> titleVariants,
    bool Function()? shouldCancel,
  }) async {
    searches.add(keyword);
    return parseLegacyJsSearchResults(
      payload: [
        {'title': 'Filtered', 'classification': 'adult', 'href': 'blocked'},
        {
          'title': 'Edition',
          'href': 'book',
          'aliases': [keyword],
          'subtitle': '2020',
        },
      ],
      addonId: addon.id,
      addonName: 'Demo',
      languageCode: languageCode,
      query: keyword,
      titleVariants: titleVariants,
    );
  }

  @override
  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) async {
    if (pages) return super.readResource(addon, href, pages: true);
    if (++attempts == 1) return [];
    return [
      for (int i = 0; i < 1200; i++)
        {
          'number': i < 2 ? i : i + 105,
          'id': i,
          'name': 'Part ${i < 2 ? i : i + 105}',
        },
    ];
  }
}

class _Translations extends _Catalog {
  @override
  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) async => pages
      ? {
          'classification': 'adult',
          'paragraphs': ['Text $href'],
        }
      : [
          for (final n in [1, 2, 2.5, 3])
            for (final name in [
              'English',
              if (n != 2.5) 'Alpha',
              if (n < 2.5) 'Beta',
            ])
              {
                'number': n,
                'language': name == 'English' ? 'en' : 'ru',
                if (name != 'English') 'translation': name,
                'href': '$name $n',
                'title': '$name $n',
                'classification': 'adult',
              },
        ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const policy = AddonContentPolicy.fromPolicy(
    ContentSafetyPolicy(distribution: DistributionProfile.desktop),
  );
  test(
    'tracker uses explicit whole chapter numbers and rejects volume resets',
    () {
      final chapters = legacyJsChapters([
        for (final n in ['0', '1', '1.0', '1.5', '107'])
          {'href': n, 'number': n, 'volume': '1'},
        {'href': 'bonus', 'title': 'Chapter 108'},
      ], policy);
      expect(
        [
          for (var i = 0; i < chapters.length; i++)
            legacyJsTrackerChapter(chapters, i),
        ],
        [null, 1, 1, null, 107, null],
      );
      final reset = legacyJsChapters([
        {'href': 'a', 'number': 1, 'volume': 1},
        {'href': 'b', 'number': 1, 'volume': 2},
        {'href': 'c', 'number': 2, 'volume': 2},
      ], policy);
      expect(legacyJsTrackerChapter(reset, 2), isNull);
    },
  );

  test(
    'chapter navigation preserves fractional chapters, volumes and translations',
    () {
      final chapters = legacyJsChapters([
        for (final (volume, number, translation) in [
          (1, '0', 'A'),
          (1, '0.5', ''),
          (1, '1', 'A'),
          (1, '1', 'B'),
          (1, '2', 'B'),
          (1, '2', 'A'),
          (2, '2', 'C'),
        ])
          {
            'href': '/$volume/$number/$translation',
            'volume': volume,
            'number': number,
            'translation': translation,
          },
      ], policy);
      expect(adjacentLegacyJsChapter(chapters, 0, 1), 1);
      expect(adjacentLegacyJsChapter(chapters, 2, -1), 1);
      expect(adjacentLegacyJsChapter(chapters, 1, 1), isNull);
      expect(adjacentLegacyJsChapter(chapters, 2, 1), 5);
      expect(adjacentLegacyJsChapter(chapters, 4, -1), 3);
      expect(adjacentLegacyJsChapter(chapters, 5, 1), 6);
      expect(adjacentLegacyJsChapter(chapters, 6, -1), isNull);
    },
  );
  test('chapter navigation never jumps a gap or skips the available extra', () {
    final chapters = legacyJsChapters([
      for (final n in [1, 107, 108, 108.5, 109])
        {
          'href': 'chapter-$n',
          'number': n,
          'volume': n == 1 ? 1 : 13,
          'language': 'ru',
        },
      {'href': 'reset', 'volume': 14, 'number': 1},
      {'href': 'unnumbered', 'title': 'Bonus'},
    ], policy);
    expect(legacyJsChapterGap(chapters[0], chapters[1]), (first: 2, last: 106));
    expect(adjacentLegacyJsChapter(chapters, 0, 1), isNull);
    expect(adjacentLegacyJsChapter(chapters, 1, -1), isNull);
    for (int i = 1; i < chapters.length - 1; i++) {
      expect(adjacentLegacyJsChapter(chapters, i, 1), i + 1);
      expect(adjacentLegacyJsChapter(chapters, i + 1, -1), i);
    }
  });

  LegacyJsAddonManifest manifest(String type) =>
      LegacyJsAddonManifest.fromJson({
        'sourceName': 'Demo',
        'type': type,
        'scriptUrl': 'demo.js',
        'baseUrl': 'https://library.example.org/',
        'pageHosts': ['img.example.org'],
      });
  test(
    'web migrates existing modules and can import, back up and restore readers',
    () async {
      const prefix = LegacyJsNames.webFilePrefix;
      const old = {
        'sourceName': 'Existing',
        'author': 'Example',
        'scriptUrl': 'existing.js',
        'type': 'anime',
      };
      SharedPreferences.setMockInitialValues({
        '${prefix}registry.json': jsonEncode({
          'addons': [
            {
              'id': 'existing-web',
              'manifest': old,
              'manifestUrl': 'mirushin-local-addon://clipboard/legacy',
              'enabled': false,
            },
          ],
        }),
        '${prefix}existing-web/manifest.json': jsonEncode(old),
        '${prefix}existing-web/module.js': '// existing',
      });
      final store = LegacyJsAddonStore();
      final original = (await store.loadInstalled()).single;
      expect(await store.readScript(original), '// existing');
      Map<String, Object> entry(String name, String type) => {
        'manifestUrl': 'mirushin-local-addon://clipboard/old-$name',
        'localFiles': {
          'manifest': {
            'name': '$name.json',
            'content': jsonEncode({
              'sourceName': name,
              'author': 'Example',
              'scriptUrl': '$name.js',
              'type': type,
            }),
          },
          'script': {'name': '$name.js', 'content': '// $type'},
        },
      };
      final bundle = jsonEncode({
        'addons': [entry('Reader', 'manga'), entry('Text', 'novel')],
      });
      for (var i = 0; i < 2; i++) {
        final result = await store.importInstalledJson(bundle);
        expect(result.failures, isEmpty);
        expect(result.installed, 2);
        expect(result.addonIds.first, 'reader-1e809830');
      }
      final installed = await store.loadInstalled();
      expect(installed.map((a) => a.manifest.sourceName), [
        'Reader',
        'Text',
        'Existing',
      ]);
      expect(installed.last.enabled, isFalse);
      final backup = await MiruShinBackupService.create();
      final exported = await backup.createBackupJson();
      await store.remove(installed.first.id);
      await expectLater(
        store.readScript(installed.first),
        throwsA(isA<LegacyJsAddonException>()),
      );
      await backup.importBackupJson(exported);
      expect((await store.loadInstalled()).length, 3);
      expect(await store.readScript(installed.first), '// manga');
      expect(await store.readScript(original), '// existing');
      expect(
        (jsonDecode(await store.exportInstalledJson())['addons'] as List),
        hasLength(3),
      );
    },
    skip: !kIsWeb,
  );

  test('reader manifests are explicit, separate from generic video', () {
    for (final t in ['video', 'all', 'anime', 'multi', '']) {
      expect(legacyReadingTypes(manifest(t)), isEmpty);
    }
    final manga = manifest('manga/manhwa/manhua');
    expect(legacyReadingTypes(manga), addonComicTypes);
    expect(legacyVideoTypes(manga), isEmpty);
    expect(legacyReadingTypes(manifest('novel')), {'novel'});
    final addon = LegacyJsInstalledAddon.fromJson({
      'id': 'reader',
      'enabled': true,
      'manifest': {...manga.toJson(), 'classification': 'adult'},
    });
    const adult = ContentSafetyPolicy(
      distribution: DistributionProfile.desktop,
      deviceAdultConfirmed: true,
      deviceAdultOptIn: true,
    );
    expect(
      canBrowseLegacyJsReader(addon, const ContentSafetyPolicy()),
      isFalse,
    );
    expect(canBrowseLegacyJsReader(addon, adult), isTrue);
    expect(
      canBrowseLegacyJsReader(
        addon,
        const ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          deviceAdultConfirmed: true,
          deviceAdultOptIn: true,
        ),
      ),
      isFalse,
    );
    expect(
      canBrowseLegacyJsReader(addon.copyWith(enabled: false), adult),
      isFalse,
    );
  });
  test(
    'chapters preserve order, zero, fractional and distinct translation IDs',
    () {
      final chapters = legacyJsChapters(
        jsonEncode({
          'chapters': [
            {'number': 0, 'href': 'a'},
            {'number': 0.5, 'href': 'b'},
            {'number': 0.5, 'href': 'c'},
            {'number': 1, 'href': 'b'},
            {'number': 2, 'href': 'x', 'classification': 'adult'},
          ],
        }),
        policy,
      );
      expect(chapters.map((e) => e.href), ['a', 'b', 'c']);
      expect(chapters.first.label, '0');
      expect(chapters.last.label, '0.5');
      expect(legacyJsChapters([], policy), isEmpty);
    },
  );
  test(
    'reader pages fail closed on bad schemes, hosts, sizes and classifications',
    () {
      final m = manifest('manga');
      const page = 'https://img.example.org/p.jpg';
      expect(
        legacyJsReading(
          {
            'pages': [
              page,
              {'url': page},
            ],
          },
          m,
          policy,
        ).images.length,
        2,
      );
      for (final bad in [
        [],
        ['http://img.example.org/0'],
        ['https://public.example.net/a'],
        ['https://user:pass@img.example.org/'],
        ['https://img.example.org:9443/'],
        [
          {'url': page, 'artworkClassification': 'adult'},
        ],
        List.filled(501, page),
        {
          'paragraphs': ['A'],
          'classification': 'adult',
        },
        {
          'pages': [page],
          'classification': 'unknown',
        },
        {
          'paragraphs': [''],
        },
      ]) {
        expect(() => legacyJsReading(bad, m, policy), throwsA(anything));
      }
      expect(
        legacyJsReading(
          {
            'paragraphs': ['Text'],
          },
          m,
          policy,
        ).paragraphs,
        ['Text'],
      );
    },
  );
  test(
    'valid numeric IDs survive and invalid lists are not reported as empty',
    () {
      expect(
        legacyJsChapters([
          {'id': 0},
          {'id': 0, 'number': 0},
        ], policy).single.href,
        '0',
      );
      for (final entry in [
        {'id': 'a'},
        {'id': 'b', 'classification': 'adult', 'number': 1},
      ]) {
        expect(
          () => legacyJsChapters([entry], policy),
          throwsA(isA<LegacyJsAddonException>()),
        );
      }
    },
  );

  const web = ContentSafetyPolicy(
    distribution: DistributionProfile.officialWeb,
    adultEligible: true,
    tmdbAdultOptIn: true,
  );
  LegacyJsInstalledAddon imported({
    String type = 'manga',
    String rating = 'adult',
  }) => LegacyJsInstalledAddon.fromJson({
    'id': 'book',
    'manifestUrl': 'mirushin-local-addon://clipboard/12345678',
    'enabled': true,
    'manifest': {...manifest(type).toJson(), 'classification': rating},
  });

  test(
    'Web opt-in applies only to an enabled locally imported adult reader',
    () {
      final addon = imported();
      expect(canBrowseLegacyJsReader(addon, web), isTrue);
      expect(web.allowsAdultCatalog, isFalse);
      expect(web.allowsAddonClaim(ContentRating.adult), isFalse);
      expect(
        canBrowseLegacyJsReader(imported(type: 'manga/movie'), web),
        isFalse,
      );
      expect(
        canBrowseLegacyJsReader(addon.copyWith(enabled: false), web),
        isFalse,
      );
      for (final rating in [
        'unknown',
        'explicit',
        'sexualized',
        'prohibited',
        'nsfw',
      ]) {
        expect(canBrowseLegacyJsReader(imported(rating: rating), web), isFalse);
      }
      for (final policy in const [
        ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          adultEligible: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          guestDeclared: true,
          deviceAdultOptIn: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          adultEligible: true,
          tmdbAdultOptIn: true,
          knownMinor: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          aniListAdultOptIn: true,
          adultEligible: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.officialWeb,
          storeEdition: true,
          adultEligible: true,
          tmdbAdultOptIn: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.googlePlay,
          adultEligible: true,
          tmdbAdultOptIn: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.appleAppStore,
          adultEligible: true,
          tmdbAdultOptIn: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.microsoftStore,
          adultEligible: true,
          tmdbAdultOptIn: true,
        ),
        ContentSafetyPolicy(
          distribution: DistributionProfile.iosNotarized,
          adultEligible: true,
          tmdbAdultOptIn: true,
        ),
      ]) {
        expect(canBrowseLegacyJsReader(addon, policy), isFalse);
      }
      final local = legacyReaderPolicy(addon, web);
      expect(
        legacyJsChapters({
          'classification': 'adult',
          'chapters': [
            {'href': 'first', 'number': 1, 'classification': 'general'},
          ],
        }, local).single.rating,
        AddonRating.adult,
      );
      expect(
        legacyReaderPolicy(
          imported(rating: 'general'),
          web,
        ).allows([AddonRating.adult]),
        isFalse,
      );
      expect(
        legacyJsChapters([
          {'href': 'yes', 'number': 1, 'classification': 'adult'},
          {'href': 'no', 'number': 2, 'classification': 'explicit'},
        ], local).single.href,
        'yes',
      );
      expect(
        () => legacyJsReading(
          {
            'pages': [
              {
                'url': 'https://img.example.org/1.jpg',
                'classification': 'prohibited',
              },
            ],
          },
          addon.manifest,
          local,
        ),
        throwsA(isA<LegacyJsAddonException>()),
      );
    },
  );

  test(
    'translations count editions once and never guess a duplicate or different language',
    () {
      final chapters = legacyJsChapters([
        for (final (id, n, code) in [
          ('a', 1, 'en'),
          ('b', 1, 'es'),
          ('c', 2, 'en'),
          ('d', 2, 'EN'),
          ('e', 3, 'pt_BR'),
        ])
          {'href': id, 'number': n, 'language': code},
      ], policy);
      final variants = ReaderTranslations([
        for (final c in chapters) (c.number!, c.translation),
      ]);
      expect(variants.options[(language: '*', team: '*')], 3);
      expect(variants.options[(language: 'en', team: '*')], 2);
      expect(variants.indices((language: 'en', team: '')), [0, 2, 3]);
      expect(variants.indices((language: 'pt-br', team: '')), [4]);
      expect(adjacentLegacyJsChapter(chapters, 0, 1), isNull);
      expect(adjacentLegacyJsChapter(chapters, 1, 1), isNull);
      expect(adjacentLegacyJsChapter(chapters, 2, -1), 0);
      expect(adjacentLegacyJsChapter(chapters, 3, 1), isNull);
      expect(readerTranslation('*', ' * '), (language: '', team: ''));
    },
  );

  testWidgets(
    'eligible Web reader filters both chapter lists, restores the choice and stops on opt-out',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'legacyAddons.enabled.v1': true,
        'legacyAddons.acknowledgedIds.v1': <String>['book'],
        LegacyJsNames.sourceLanguagesKey: <String>['en'],
      });
      final runtime = _Translations();
      var content = web;
      final container = ProviderContainer(
        overrides: [
          readerRepositoryProvider.overrideWithValue(null),
          _emptyMangaLibrary,
          universalAddonsProvider.overrideWith(_NoNetwork.new),
          legacyJsAddonsProvider.overrideWith(() => _Installed(imported())),
          legacyJsRuntimeProvider.overrideWith((_) => runtime),
          metadataContentPolicyProvider.overrideWith((_) => content),
        ],
      );
      addTearDown(container.dispose);
      const item = MediaItem(
        id: 'anilist:manga:77',
        title: 'Moon',
        originalTitle: 'Moon',
        overview: '',
        type: MediaType.manga,
        year: 2022,
        posterUrl: '',
        backdropUrl: '',
        rating: 8,
        genres: [],
        sourceProvider: 'AniList Manga',
        statusLabel: 'FINISHED',
        externalIds: {
          'anilist': '77',
          'anilist_type': 'MANGA',
          'anilist_is_adult': 'false',
        },
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [_Strings()],
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            home: const LibraryAddonReadingSourcesPage(item: item),
          ),
        ),
      );
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.pumpAndSettle();
      await tap(find.text('Filtered'));
      expect(find.text('All languages'), findsOneWidget);
      await tap(find.text('Russian'));
      await tap(find.text('Beta'));
      await tap(find.text('Apply'));
      expect(find.text('English 1'), findsNothing);
      expect(find.text('Alpha 1'), findsNothing);
      expect(find.text('Beta 2'), findsOneWidget);
      await tap(find.text('Beta 1'));
      expect(find.text('Text Beta 1'), findsOneWidget);
      AddonPageReader reader() =>
          tester.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader().source!.chapters.map((c) => c.title), [
        'Beta 1',
        'Beta 2',
      ]);
      await tap(find.text('Next chapter'));
      expect(find.text('Text Beta 2'), findsOneWidget);
      expect(reader().nextChapter, isNull);
      await tap(find.byIcon(Icons.format_list_bulleted_rounded));
      await tap(find.byType(ReaderTranslationButton));
      await tap(find.text('English'));
      await tap(find.text('Apply'));
      expect(find.text('Text English 2'), findsOneWidget);
      expect(reader().source!.chapters.length, 4);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('English 3'), findsOneWidget);
      expect(find.text('Beta 2'), findsNothing);
      await tap(find.text('Find Sources'));
      await tap(find.text('Filtered'));
      expect(find.text('All languages'), findsNothing);
      expect(
        tester
            .widget<ReaderTranslationButton>(
              find.byType(ReaderTranslationButton),
            )
            .current,
        (language: 'en', team: ''),
      );
      expect(find.text('Beta 2'), findsNothing);
      await tap(find.byKey(const ValueKey('continue-chapter')));
      expect(find.text('Text English 2'), findsOneWidget);
      content = const ContentSafetyPolicy(
        distribution: DistributionProfile.officialWeb,
        adultEligible: true,
      );
      container.invalidate(metadataContentPolicyProvider);
      await tester.pumpAndSettle();
      expect(find.text('Text English 2'), findsNothing);
      expect(
        find.text('Reading stopped due to content settings.'),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Filtered'), findsNothing);
      expect(runtime.searches, isNotEmpty);
    },
  );

  testWidgets(
    'a filtered list cannot skip an extra and accepted resume takes precedence',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'legacyAddons.enabled.v1': true,
        'legacyAddons.acknowledgedIds.v1': <String>['book'],
      });
      final addon = imported();
      final runtime = _Translations();
      final container = ProviderContainer(
        overrides: [
          readerRepositoryProvider.overrideWithValue(null),
          legacyJsAddonsProvider.overrideWith(() => _Installed(addon)),
          legacyJsRuntimeProvider.overrideWith((_) => runtime),
          metadataContentPolicyProvider.overrideWithValue(web),
        ],
      );
      addTearDown(container.dispose);
      await container.read(legacyAddonAccessProvider.future);
      final match = (await runtime.searchResults(
        addon: addon,
        keyword: 'Moon',
        languageCode: 'en',
        titleVariants: [],
      )).first;
      Future<void> display({ResumeChoice? resume}) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: const [_Strings()],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
              home: Scaffold(
                body: LegacyJsChapterPicker(
                  key: ValueKey(resume),
                  addon: addon,
                  match: match,
                  resume: resume,
                  onFindSources: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await display();
      for (final name in ['Russian', 'Alpha', 'Apply', 'Alpha 2']) {
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }
      AddonPageReader reader() =>
          tester.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect(reader().source!.chapters.map((c) => c.title), [
        'Alpha 1',
        'Alpha 2',
        'Alpha 3',
      ]);
      expect(reader().nextChapter, isNull);
      expect(reader().source!.preload, isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await display(
        resume: ResumeChoice(
          addon: addon.id,
          addonName: 'Demo',
          match: match,
          number: 2,
          entry: resumeEntryKey('English 2'),
        ),
      );
      expect(find.text('Text English 2'), findsOneWidget);
      expect(reader().source!.translations!.current, (
        language: 'en',
        team: '',
      ));
    },
  );

  for (final width in [360.0, 1100.0]) {
    testWidgets(
      'reading uses the Watch picker at ${width}px and recovers from empty chapters',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({
          'legacyAddons.enabled.v1': true,
          'legacyAddons.acknowledgedIds.v1': <String>['book'],
          LegacyJsNames.sourceLanguagesKey: <String>['ru', 'en'],
        });
        final addon = LegacyJsInstalledAddon.fromJson({
          'id': 'book',
          'enabled': true,
          'manifest': manifest('manga').toJson(),
        });
        final catalog = _Catalog();
        const item = MediaItem(
          id: 'anilist:manga:77',
          title: 'Paper Moon',
          originalTitle: 'Paper Moon',
          aliases: ['Бумажная луна'],
          overview: '',
          type: MediaType.manga,
          year: 2022,
          posterUrl: '',
          backdropUrl: '',
          rating: 8,
          genres: [],
          sourceProvider: 'AniList Manga',
          statusLabel: 'FINISHED',
          externalIds: {
            'anilist': '77',
            'anilist_type': 'MANGA',
            'anilist_is_adult': 'false',
          },
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              readerRepositoryProvider.overrideWithValue(null),
              _emptyMangaLibrary,
              universalAddonsProvider.overrideWith(_NoNetwork.new),
              legacyJsAddonsProvider.overrideWith(() => _Installed(addon)),
              legacyJsRuntimeProvider.overrideWith((_) => catalog),
            ],
            child: MaterialApp(
              localizationsDelegates: const [_Strings()],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
              home: const LibraryAddonReadingSourcesPage(item: item),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(catalog.searches, ['Бумажная луна']);
        expect(find.byType(SourceMediaHeader), findsOneWidget);
        expect(find.byType(SourceSelectionTabs), findsOneWidget);
        expect(find.text('Search language priority'), findsOneWidget);
        expect(find.text('Filtered'), findsNothing);
        expect(find.byType(SourceResultTile), findsOneWidget);
        expect(
          tester.widget<SourceResultTile>(find.byType(SourceResultTile)).score,
          1.0,
        );
        await tester.tap(find.byIcon(Icons.manage_search_rounded));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Custom');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(catalog.searches.last, 'Custom');
        await tester.tap(find.text('Edition'));
        await tester.pumpAndSettle();
        expect(find.textContaining('This edition'), findsOneWidget);
        expect(find.text('Choose Chapter'), findsOneWidget);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Part 0'), findsOneWidget);
        expect(
          find.textContaining('Chapters in this edition · 1200'),
          findsOneWidget,
        );
        expect(
          find.text('Chapters 2–106 are unavailable in this edition.'),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Find Sources'));
        await tester.pumpAndSettle();
        expect(find.byType(SourceResultTile), findsOneWidget);
        await tester.tap(find.text('Choose Chapter'));
        await tester.pumpAndSettle();
        expect(find.byType(SourceEntryTile).evaluate().length, lessThan(30));
        await tester.tap(find.text('Part 1'));
        await tester.pumpAndSettle();
        expect(find.text('Text 1'), findsOneWidget);
        final reader = tester.widget<AddonPageReader>(
          find.byType(AddonPageReader),
        );
        expect(reader.onFinish, isNotNull);
        expect(reader.autoFinish, isTrue);
        expect(reader.nextChapter, isNull);
        expect(reader.source!.preload, isNull);
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(AddonPageReader)),
          listen: false,
        );
        await tester.tap(find.byTooltip('Reader settings'));
        await tester.pumpAndSettle();
        final toggle = find.text('Auto Progress');
        await tester.scrollUntilVisible(
          toggle.hitTestable(),
          200,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          scope.read(playerSettingsProvider).requireValue.autoAnilistSync,
          isFalse,
        );
        expect(
          tester
              .widget<AddonPageReader>(find.byType(AddonPageReader))
              .autoFinish,
          isFalse,
        );
        // An older callback still queued behind a page checkpoint checks the latest switch.
        expect(await reader.onFinish!(true), isFalse);
        await tester.tap(find.byType(CloseButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Part 1'));
        await tester.pumpAndSettle();
        expect(
          find.text('Chapters 2–106 are unavailable in this edition.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Part 107'));
        await tester.pumpAndSettle();
        expect(find.text('Text 2'), findsOneWidget);
        expect(
          tester
              .widget<AddonPageReader>(find.byType(AddonPageReader))
              .nextChapter,
          isNotNull,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Continue reading'), findsNothing);
        expect(find.text('Continue Ch. 107'), findsOneWidget);
        await tester.tap(find.text('Find Sources'));
        await tester.pumpAndSettle();
        expect(catalog.searches.last, 'Custom');
        expect(
          tester
              .widget<SourceResultTile>(find.byType(SourceResultTile))
              .selected,
          isTrue,
        );
        await tester.tap(find.text('Choose Chapter'));
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(LibraryAddonReadingSourcesPage)),
          listen: false,
        );
        await container
            .read(legacyAddonAccessProvider.notifier)
            .setEnabled(false);
        await tester.pumpAndSettle();
        expect(find.byType(SourceChapterTile), findsNothing);
        expect(find.byType(SourceResultTile), findsNothing);
      },
    );
  }

  testWidgets('browse, move between chapters, resume and revoke access', (
    tester,
  ) async {
    final addon = LegacyJsInstalledAddon.fromJson({
      'id': 'book',
      'enabled': true,
      'manifest': manifest('novel').toJson(),
    });
    SharedPreferences.setMockInitialValues({
      'legacyAddons.enabled.v1': true,
      'legacyAddons.acknowledgedIds.v1': <String>['book'],
    });
    final container = ProviderContainer(
      overrides: [
        readerRepositoryProvider.overrideWithValue(null),
        legacyJsAddonsProvider.overrideWith(() => _Installed(addon)),
        legacyJsRuntimeProvider.overrideWith((_) => _ReaderRuntime()),
        metadataContentPolicyProvider.overrideWithValue(
          const ContentSafetyPolicy(distribution: DistributionProfile.desktop),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(legacyAddonAccessProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          localizationsDelegates: const [_Strings()],
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () => openLegacyJsReader(context, addon),
                    child: const Text('Browse'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tap('Browse');
    await tester.enterText(find.byType(TextField), 'Book');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tap('Found Book');
    await tap('Chapter one');
    expect(find.text('Text one'), findsOneWidget);
    final route = ModalRoute.of(tester.element(find.byType(AddonPageReader)))!;
    expect(route.popGestureEnabled, isTrue);
    expect(
      tester.widget<AddonPageReader>(find.byType(AddonPageReader)).onFinish,
      isNull,
    );
    expect(find.byKey(const ValueKey('reader-next-chapter')), findsOneWidget);
    await tap('Next chapter');
    expect(find.byKey(const ValueKey('reader-next-chapter')), findsNothing);
    expect(find.text('Text two'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('continue-chapter')));
    await tester.pumpAndSettle();
    expect(find.text('Text two'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    // The chapter list opens first. Reading starts only when it is chosen.
    await tap('Browse');
    await tester.enterText(find.byType(TextField), 'Book');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tap('Found Book');
    expect(find.text('Text two'), findsNothing);
    expect(find.byKey(const ValueKey('continue-chapter')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('continue-chapter')));
    await tester.pumpAndSettle();
    expect(find.text('Text two'), findsOneWidget);
    await container.read(legacyAddonAccessProvider.notifier).setEnabled(false);
    await tester.pumpAndSettle();
    expect(find.text('Text two'), findsNothing);
    expect(
      find.text('Reading stopped due to content settings.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'text sections render as inert text and save the current section',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final seen = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [_Strings()],
          home: AddonPageReader(
            title: 'Reader',
            count: 2,
            asText: true,
            rtl: false,
            initialPage: 0,
            read: (i) async => Uint8List.fromList(utf8.encode('Section $i')),
            onPage: (i) async {
              seen.add(i);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Section 0',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Section 1',
        ),
        findsOneWidget,
      );
      expect(seen, [0, 1]);
    },
  );
}
