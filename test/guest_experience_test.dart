import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/widgets/compact_switch.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/catalog/application/catalog_mode.dart';
import 'package:mirushin/features/library/application/canonical_library_repository.dart';
import 'package:mirushin/features/library/data/canonical_library_database.dart';
import 'package:mirushin/features/library/domain/canonical_library_models.dart';
import 'package:mirushin/features/media_details/application/anilist_connections.dart';
import 'package:mirushin/features/media_details/application/watch_order_provider.dart';
import 'package:mirushin/features/media_details/domain/watch_order.dart';
import 'package:mirushin/features/media_details/presentation/media_details_page.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/player/application/player_settings.dart';
import 'package:mirushin/features/profile/domain/local_statistics.dart';
import 'package:mirushin/features/profile/presentation/profile_page.dart';
import 'package:mirushin/features/settings/application/settings_state.dart';
import 'package:mirushin/features/settings/presentation/settings_page.dart';
import 'package:mirushin/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/welcome/application/welcome_prompt.dart';
import 'package:mirushin/features/welcome/presentation/welcome_page.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _anime = MediaItem(
  id: 'anilist:1',
  title: 'Quiet Harbor',
  originalTitle: 'Quiet Harbor',
  overview: 'A fixture.',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 8.2,
  genres: ['Drama', 'Mystery'],
  sourceProvider: 'AniList',
  externalIds: {
    'anilist': '1',
    'mal': '1',
    'anilist_type': 'ANIME',
    'anilist_is_adult': 'false',
    'anilist_country': 'JP',
    'anilist_title_native': '静かな港',
    'anilist_title_romaji': 'Shizuka na Minato',
    'anilist_title_english': 'Quiet Harbor',
  },
  episodeCount: 12,
  runtimeMinutes: 24,
  statusLabel: 'FINISHED',
);

// Almost as wide as the page: one line fits without the chip's own padding only.
const _russianName = 'Тихая гавань и маяки';

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('en'),
  theme: EditorialTheme.fromLegacy(AppTheme.dark()),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  home: Scaffold(body: home),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'catalog.mode': 'anilist',
      'settings.appLanguage': 'en',
    });
  });

  void useSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  final watch = find.byKey(const ValueKey('details-watch-action'));
  final library = find.byKey(const ValueKey('details-edit-action'));
  bool filled(Finder button) => find
      .descendant(of: button, matching: find.byType(FilledButton))
      .evaluate()
      .isNotEmpty;

  bool comesBefore(WidgetTester tester, Finder first, Finder second) {
    final a = tester.getTopLeft(first);
    final b = tester.getTopLeft(second);
    return a.dy < b.dy || (a.dy == b.dy && a.dx < b.dx);
  }

  Future<ProviderContainer> pumpDetails(
    WidgetTester tester, {
    required List<NetworkAddon> addons,
    MediaItem item = _anime,
  }) async {
    final database = CanonicalLibraryDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        canonicalLibraryDatabaseProvider.overrideWithValue(database),
        universalAddonsProvider.overrideWith(() => _Addons(addons)),
        mediaDetailsProvider.overrideWith((ref, id) async => item),
        titleConnectionsProvider.overrideWith((ref, key) async => null),
        watchOrderProvider(1).overrideWith((ref) async => const WatchOrder()),
        russianCatalogTitleProvider.overrideWith(
          (ref, key) async => _russianName,
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(MediaDetailsPage(id: item.id)),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('a guest can add a title and it stays in the local library', (
    tester,
  ) async {
    useSize(tester, const Size(390, 844));
    final container = await pumpDetails(tester, addons: const []);

    expect(
      find.descendant(of: library, matching: find.text('Add to Library')),
      findsOneWidget,
    );
    expect(filled(library), isTrue);
    expect(filled(watch), isFalse);
    expect(comesBefore(tester, library, watch), isTrue);

    await tester.tap(library);
    await tester.pumpAndSettle();
    expect(find.text('Not chosen'), findsOneWidget);
    final save = find.text('Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final saved = await container.read(trackerLocalAnimeLibraryProvider.future);
    expect(saved.folders.single.status, AniListListStatus.planning);
    expect(
      saved.folders.single.entries.single.mediaItem.title,
      'Shizuka na Minato',
    );
    expect(find.text('Saved to Library'), findsOneWidget);
    expect(
      find.descendant(of: library, matching: find.text('Edit')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
    'cancelling Add to Library keeps manga and anime out of the list',
    (tester) async {
      useSize(tester, const Size(390, 844));
      const manga = MediaItem(
        id: 'anilist:manga:1',
        title: 'Manga',
        originalTitle: 'Manga',
        overview: '',
        type: MediaType.manga,
        year: 2020,
        posterUrl: '',
        backdropUrl: '',
        rating: 8,
        genres: [],
        sourceProvider: 'AniList',
        statusLabel: 'FINISHED',
        externalIds: {
          'anilist': '1',
          'anilist_type': 'MANGA',
          'anilist_is_adult': 'false',
        },
      );
      for (final item in [manga, _anime]) {
        final container = await pumpDetails(
          tester,
          addons: const [],
          item: item,
        );
        await tester.tap(library);
        await tester.pumpAndSettle();
        expect(find.text('Not chosen'), findsOneWidget);
        if (item.isReading) {
          expect(
            tester.getTopLeft(find.text('Volumes read')).dy,
            greaterThan(tester.getTopLeft(find.text('Progress')).dy),
          );
          expect(
            tester.getTopLeft(find.text('Volumes read')).dy,
            lessThan(tester.getTopLeft(find.text('Score')).dy),
          );
        }
        await tester.tap(find.byTooltip('Increase').first);
        final cancel = find.text('Cancel');
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        final saved = await container.read(
          (item.isReading
                  ? trackerLocalMangaLibraryProvider
                  : trackerLocalAnimeLibraryProvider)
              .future,
        );
        expect(saved.folders.expand((f) => f.entries), isEmpty);
        expect(find.text('Add to Library'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      }
    },
  );

  testWidgets('a new title with progress is saved as started', (tester) async {
    useSize(tester, const Size(390, 844));
    final container = await pumpDetails(tester, addons: const []);

    await tester.tap(library);
    await tester.pumpAndSettle();
    expect(find.text('Not chosen'), findsOneWidget);
    expect(find.text('AniList options'), findsNothing);
    expect(find.text('MyAnimeList options'), findsNothing);
    await tester.tap(find.byTooltip('Increase').first);
    await tester.pumpAndSettle();
    final save = find.text('Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final saved = await container.read(trackerLocalAnimeLibraryProvider.future);
    expect(saved.folders.single.status, AniListListStatus.current);
    expect(saved.folders.single.entries.single.progress, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('every name of a title can be copied', (tester) async {
    useSize(tester, const Size(390, 844));
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text']);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpDetails(tester, addons: const []);
    const names = ['静かな港', 'Shizuka na Minato', 'Quiet Harbor', _russianName];
    for (final text in names) {
      final name = find.byKey(ValueKey('details-name-$text'));
      await tester.ensureVisible(name);
      await tester.pumpAndSettle();
      // The whole name is visible, on several lines when one is too short.
      final line = tester.renderObject<RenderParagraph>(
        find.descendant(of: name, matching: find.byType(RichText)).first,
      );
      expect(
        line.size.height,
        greaterThanOrEqualTo(line.getMaxIntrinsicHeight(line.size.width)),
      );
      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(find.text('Title copied'), findsOneWidget);
      // The message covers the bottom of the page for a moment.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }
    expect(copied, names);
    expect(find.text('Romaji'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Watch is the main action once a video addon is installed', (
    tester,
  ) async {
    useSize(tester, const Size(390, 844));
    await pumpDetails(
      tester,
      addons: [
        NetworkAddon(
          key: 'a' * 64,
          url: Uri.parse('https://video.invalid/manifest.json'),
          allowLocal: false,
          rawCapabilities: null,
          rawManifest: const {
            'id': 'org.example.video',
            'name': 'Example',
            'version': '1.0.0',
            'types': ['anime', 'series', 'movie'],
            'catalogs': <Object>[],
            'resources': ['stream'],
          },
        ),
      ],
    );
    expect(filled(watch), isTrue);
    expect(filled(library), isFalse);
    expect(comesBefore(tester, watch, library), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  final entry = AniListAnimeListEntry(
    id: 0,
    status: AniListListStatus.current,
    progress: 5,
    repeat: 1,
    score: 8,
    mediaItem: _anime,
    updatedAt: DateTime(2026, 12, 20).millisecondsSinceEpoch ~/ 1000,
  );

  test('local statistics count rewatches and ignore missing scores', () {
    final stats = localLibraryStatistics([
      entry,
      const AniListAnimeListEntry(
        id: 0,
        status: AniListListStatus.planning,
        progress: 0,
        score: 0,
        mediaItem: _anime,
      ),
    ], manga: false);
    expect(stats.count, 2);
    expect(stats.episodesWatched, 17);
    expect(stats.minutesWatched, 17 * 24);
    expect(stats.meanScore, 8);
    expect(stats.genres.map((genre) => (genre.label, genre.count)), [
      ('Drama', 2),
      ('Mystery', 2),
    ]);
  });

  test('local activity leaves out imports and sync', () {
    LibraryActivityEvent event(LibraryOriginKind origin) =>
        LibraryActivityEvent(
          operationId: origin.name,
          localId: '1',
          deviceId: 'd',
          originKind: origin,
          intent: LibraryMutationIntent.edit,
          fields: const {},
          before: const {},
          after: const {},
          targets: const {},
          occurredAt: DateTime(2026, 12, 20, 15),
          deliveryStates: const {},
        );
    final days = localActivityDays(LibraryOriginKind.values.map(event));
    expect(days.single.count, 2);
    expect(
      days.single.date,
      DateTime(2026, 12, 20).millisecondsSinceEpoch ~/ 1000,
    );
  });

  for (final size in const [Size(320, 740), Size(1280, 900)]) {
    testWidgets('guest profile shows local data at ${size.width}', (
      tester,
    ) async {
      useSize(tester, size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            trackerLocalAnimeLibraryProvider.overrideWith(
              (_) async => TrackerLocalAnimeLibrary(
                folders: [
                  AniListAnimeListFolder(
                    name: 'Watching',
                    status: AniListListStatus.current,
                    entries: [entry],
                  ),
                ],
                pendingMutations: const [],
              ),
            ),
            trackerLocalMangaLibraryProvider.overrideWith(
              (_) async => const TrackerLocalAnimeLibrary(
                folders: [],
                pendingMutations: [],
              ),
            ),
            libraryActivityProvider.overrideWith((_) => Stream.value(const [])),
          ],
          child: _app(const ProfilePage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Want the full profile?'), findsOneWidget);
      expect(find.text('Statistics'), findsOneWidget);
      expect(find.text('17'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text(_anime.title),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Watching · 5/12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a guest can change the library preferences in Settings', (
    tester,
  ) async {
    useSize(tester, const Size(360, 740));
    await tester.pumpWidget(ProviderScope(child: _app(const SettingsPage())));
    await tester.pumpAndSettle();
    final list = find.byType(Scrollable).first;
    final toggle = find.descendant(
      of: find.widgetWithText(SettingsRow, 'Auto Progress'),
      matching: find.byType(CompactSwitch),
    );
    await tester.scrollUntilVisible(toggle, 200, scrollable: list);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(toggle));
    expect(
      container.read(playerSettingsProvider).requireValue.autoAnilistSync,
      isTrue,
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      container.read(playerSettingsProvider).requireValue.autoAnilistSync,
      isFalse,
    );

    final page = find.byType(DropdownButton<AniListLibraryDefaultPage>);
    await tester.scrollUntilVisible(page, 200, scrollable: list);
    await tester.ensureVisible(page);
    await tester.pumpAndSettle();
    await tester.tap(page);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Planning').last);
    await tester.pumpAndSettle();
    expect(
      container.read(settingsProvider).anilistLibraryDefaultPage,
      AniListLibraryDefaultPage.planning,
    );
    expect(tester.takeException(), isNull);
  });

  test('welcome appears only on a fresh installation', () async {
    Future<bool> show(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      return claimWelcome(await SharedPreferences.getInstance());
    }

    expect(await show({}), isTrue);
    expect(await show({'settings.themeMode': 'dark'}), isFalse);
    expect(await show({'welcome.pending': true, 'catalog.mode': 'x'}), isTrue);
    expect(await show({'welcome.pending': false}), isFalse);
  });

  test('welcome waits for the next start after a shared link', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    expect(await claimWelcome(preferences), isTrue);
    // The linked title page saves settings without showing the welcome page.
    await preferences.setString('settings.themeMode', 'dark');
    expect(await claimWelcome(preferences), isTrue);
    await finishWelcome();
    expect(await claimWelcome(preferences), isFalse);
  });

  testWidgets('welcome saves the choices and opens the Board as a guest', (
    tester,
  ) async {
    useSize(tester, const Size(320, 640));
    SharedPreferences.setMockInitialValues({'welcome.pending': true});
    final router = GoRouter(
      initialLocation: '/welcome',
      routes: [
        GoRoute(path: '/welcome', builder: (_, _) => const WelcomePage()),
        GoRoute(path: '/board', builder: (_, _) => const Text('board')),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, ref, _) => MaterialApp.router(
            routerConfig: router,
            theme: EditorialTheme.fromLegacy(AppTheme.dark()),
            locale: ref.watch(settingsProvider.select((s) => s.appLocale)),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('welcome.pending'), isTrue);

    await tester.runAsync(() => AppLocalizations.load(const Locale('ru')));
    await tester.tap(find.byKey(const ValueKey('welcome-language-ru')));
    await tester.pumpAndSettle();
    expect(find.text('Что вы смотрите?'), findsOneWidget);
    expect(find.byKey(const ValueKey('welcome-sign-in')), findsOneWidget);

    // Russian titles are suggested with the Russian interface.
    final titles = find.byKey(const ValueKey('welcome-titles-RUSSIAN'));
    await tester.ensureVisible(titles);
    expect(tester.getSemantics(titles), isSemantics(isSelected: true));
    expect(preferences.getString('settings.anilistTitleLanguage'), isNull);
    expect(tester.takeException(), isNull);

    final movies = find.byKey(const ValueKey('welcome-mode-tmdb'));
    await tester.ensureVisible(movies);
    await tester.tap(movies);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('welcome-sign-in')), findsNothing);
    expect(titles, findsNothing);
    expect(tester.takeException(), isNull);

    final guest = find.byKey(const ValueKey('welcome-guest'));
    await tester.ensureVisible(guest);
    await tester.tap(guest);
    await tester.pumpAndSettle();
    expect(find.text('board'), findsOneWidget);
    expect(preferences.getBool('welcome.pending'), isFalse);
    expect(preferences.getString('settings.appLanguage'), 'ru');
    expect(preferences.getString('settings.anilistTitleLanguage'), 'RUSSIAN');
    expect(preferences.getString('catalog.mode'), CatalogMode.tmdb.name);
  });
}

class _Addons extends UniversalAddons {
  _Addons(this.addons);

  final List<NetworkAddon> addons;

  @override
  Future<List<NetworkAddon>> build() async => addons;
}
