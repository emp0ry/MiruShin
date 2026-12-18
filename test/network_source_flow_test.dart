import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/addon_shortcut.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/network_source_row.dart';
import 'package:mirushin/features/addons/presentation/source_selection_widgets.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_test_labels.dart';

const _title = MediaItem(
  id: 'anilist:123',
  title: 'Fool Night',
  originalTitle: 'Fool Night',
  overview: '',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 8,
  genres: [],
  sourceProvider: 'AniList',
  statusLabel: 'RELEASING',
  externalIds: {'anilist': '123', 'anilist_is_adult': 'false'},
  episodeCount: 12,
);

NetworkAddon fixture({required bool extended, bool search = true}) {
  final catalogs = [
    if (search)
      {
        'id': 'shows',
        'type': 'anime',
        'name': 'Shows',
        'extra': [
          {'name': 'search'},
        ],
      },
  ];
  return NetworkAddon(
    key: 'qa',
    url: Uri.parse('https://fixture.invalid/manifest.json'),
    rawManifest: {
      'id': 'test.qa',
      'name': extended ? 'Extended demo' : 'Stremio demo',
      'version': '1.0.0',
      'resources': ['stream', 'meta', if (search) 'catalog'],
      'types': ['anime'],
      'catalogs': extended ? [] : catalogs,
    },
    rawCapabilities: extended
        ? {
            'namespace': 'org.mirushin.addon',
            'version': 1,
            'classification': 'general',
            'capabilities': {'timing': 1},
            'catalogs': catalogs,
          }
        : null,
    allowLocal: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) setUpAll(() => AppLocalizations.load(const Locale("en")));
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final item in [
    _title.copyWith(
      runtimeMinutes: 25,
      posterUrl: 'https://fixture.invalid/cover.jpg',
    ),
    const MediaItem(
      id: 'anilist:manga:321',
      title: 'Chapter title',
      originalTitle: 'Chapter title',
      overview: '',
      type: MediaType.manga,
      year: 2025,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: [],
      sourceProvider: 'AniList Manga',
      statusLabel: 'FINISHED',
      externalIds: {
        'anilist': '321',
        'anilist_type': 'MANGA',
        'anilist_is_adult': 'false',
      },
      episodeCount: 7,
    ),
  ]) {
    testWidgets(
      'the entire ${item.type.name} header opens details and back stays independent',
      (tester) async {
        tester.view.physicalSize = const Size(350, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final display = item.type == MediaType.anime
            ? item.copyWith(title: 'Season title')
            : item;
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('Start')),
            ),
            GoRoute(
              path: AppRoutes.watch,
              builder: (_, _) => Scaffold(
                body: SingleChildScrollView(
                  child: SourceMediaHeader(item: display, detailsItem: item),
                ),
              ),
            ),
            GoRoute(
              path: AppRoutes.mediaDetails,
              builder: (_, state) {
                expect(state.extra, same(item));
                expect(state.pathParameters['id'], item.id);
                return Scaffold(body: Text('Details ${item.id}'));
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: const [
                if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
              ],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        router.push(AppRoutes.watchPath(item.id));
        await tester.pumpAndSettle();
        final facts = find.textContaining(
          item.type == MediaType.anime ? '25 min' : '7 chapters',
        );
        final link = find
            .ancestor(of: facts, matching: find.byType(InkWell))
            .first;
        expect(tester.widget<InkWell>(link).hoverColor, Colors.transparent);
        final surface = find
            .ancestor(of: link, matching: find.byType(Material))
            .first;
        expect(
          tester.widget<Material>(surface).type,
          MaterialType.transparency,
        );
        if (item.posterUrl.isNotEmpty) {
          expect(
            tester.getSize(find.byType(ClipRRect).last),
            const Size(48, 72),
          );
        }
        for (final target in [
          find.text(display.title),
          facts,
          if (item.posterUrl.isNotEmpty) find.byType(ClipRRect).last,
        ]) {
          await tester.tapAt(tester.getCenter(target));
          await tester.pumpAndSettle();
          expect(find.text('Details ${item.id}'), findsOneWidget);
          router.pop();
          await tester.pumpAndSettle();
          expect(facts, findsOneWidget);
        }
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Start'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('variant label keeps real quality and audio but excludes URLs', () {
    expect(AddonStream({'name': '1080p', 'title': 'RU'}).label, '1080p · RU');
    expect(
      AddonStream({
        'name': '720p',
        'description': 'https://fixture.invalid/secret',
      }).label,
      '720p',
    );
  });
  for (final extended in [false, true]) {
    testWidgets(
      'inline catalog search, Russian correction and saved choice extended=$extended',
      (tester) async {
        tester.view.physicalSize = const Size(358, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final addon = fixture(extended: extended);
        final seen = <Uri>[];
        final transport = AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                seen.add(uri);
                final ru = Uri.decodeFull(uri.toString()).contains('Ночь');
                return AddonPayload(
                  Uint8List.fromList(
                    utf8.encode(
                      jsonEncode({
                        'metas': [
                          {
                            'id': ru ? 'manual' : 'suggested',
                            'type': 'anime',
                            'classification': 'general',
                            'name': ru ? 'Ночь дурака' : 'Fool Night • 2026',
                          },
                        ],
                      }),
                    ),
                  ),
                );
              },
        );
        addTearDown(transport.close);
        final picks = <NetworkTitle?>[];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: const [
                if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
              ],
              theme: EditorialTheme.fromLegacy(AppTheme.dark()),
              home: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const SourceMediaHeader(item: _title),
                    const SizedBox(height: 16),
                    SourceSelectionTabs(
                      selectedTab: 0,
                      hasEpisodes: false,
                      onTabSelected: (_) {},
                    ),
                    const SizedBox(height: 16),
                    NetworkSourceRow(
                      item: _title,
                      addon: addon,
                      onPick: picks.add,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Fool Night • 2026'), findsOneWidget);
        expect(picks, isEmpty);
        expect(seen.single.path.contains('mirushin/v1'), extended);
        await tester.tap(find.text('Custom Search'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Ночь');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('Ночь дурака'), findsOneWidget);
        await tester.tap(find.text('Ночь дурака'));
        await tester.pumpAndSettle();
        expect(picks.single!.media.id, 'manual');
        expect(picks.single!.extended, extended);
        expect(
          (await AddonShortcut(_title.id, addon.key, addon.url).read())![1],
          'manual',
        );
        expect(seen.every((uri) => uri.path.contains('/catalog/')), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('stream-only addon never offers fictitious text search', (
    tester,
  ) async {
    final picks = <NetworkTitle?>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: const [
            if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
          ],
          home: Scaffold(
            body: NetworkSourceRow(
              item: _title,
              addon: fixture(extended: false, search: false),
              onPick: picks.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Custom Search'), findsNothing);
    await tester.tap(find.text('Find playable streams'));
    await tester.pumpAndSettle();
    expect(picks, [null]);
  });
  testWidgets(
    'closing Choose Stream does not play, explicit choice keeps protected server and checkpoint',
    (tester) async {
      const item = MediaPlaybackItem(
        id: 'demo',
        title: 'Demo',
        mediaType: MediaType.anime,
        startPosition: Duration(seconds: 55),
        servers: [
          MediaServer(
            id: 'a',
            name: '720p',
            sourceName: 'Demo',
            url: 'https://fixture.invalid/private',
          ),
          MediaServer(
            id: 'b',
            name: '1080p · CC ×2',
            sourceName: 'Demo',
            url: 'https://fixture.invalid/restricted',
            headers: {'X-Test': 'sensitive'},
          ),
        ],
      );
      final results = <MediaPlaybackItem?>[];
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          localizationsDelegates: const [
            if (kIsWeb) LibraryTestLabels() else AppLocalizations.delegate,
          ],
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () async =>
                    results.add(await chooseAddonStream(ctx, item)),
                child: const Text('Episode 1'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Episode 1'));
      await tester.pumpAndSettle();
      expect(find.text('Choose Stream'), findsOneWidget);
      expect(results, isEmpty);
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(results, [null]);
      await tester.tap(find.text('Episode 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('1080p'));
      await tester.pumpAndSettle();
      expect(results, [null]);
      expect(find.textContaining('sensitive'), findsNothing);
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(results.last!.servers.first, same(item.servers.last));
      expect(results.last!.startPosition, item.startPosition);
      expect(item.servers.first.id, 'a');
    },
  );
}
