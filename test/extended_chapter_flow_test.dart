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
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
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
  testWidgets('Find Sources opens Extended chapters and the reader', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(480, 820);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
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
      externalIds: {'anilist': '77', 'anilist_is_adult': 'false'},
    );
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
                    'chapters': [
                      for (int i = 1; i < 7; i++)
                        {
                          'id': 'c$i',
                          if (i == 2) 'trackerChapter': i,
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
                    'chapterId': p.contains('c3') ? 'c3' : 'c2',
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
    await t.tap(find.text('Chapter 2'));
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
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Chapter 2'), findsOneWidget);
  });
}
