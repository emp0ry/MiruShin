import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/legacy_js_source_providers.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/stream_selection_preferences.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch/presentation/watch_episode_tile.dart';
import 'package:mirushin/features/watch/presentation/watch_page.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _item = MediaItem(
  id: 'anilist:123',
  title: 'Fool Night',
  originalTitle: 'Fool Night',
  overview: '',
  type: MediaType.anime,
  year: 2026,
  posterUrl: '',
  backdropUrl: '',
  rating: 8.1,
  genres: [],
  sourceProvider: 'AniList',
  statusLabel: 'RELEASING',
  externalIds: {'anilist': '123', 'anilist_is_adult': 'false'},
  episodeCount: 12,
);

const _result = LegacyJsSearchResult(
  addonId: 'fixture',
  addonName: 'Demo Source',
  title: 'Ночь дурака',
  image: '',
  href: 'https://example.invalid/series',
  languageCode: 'ru',
  query: 'Fool Night',
  score: 1,
);

class _InstalledAddon extends LegacyJsAddonsController {
  @override
  LegacyJsAddonsState build() => LegacyJsAddonsState(
    loading: false,
    installed: [
      LegacyJsInstalledAddon(
        id: 'fixture',
        manifestUrl: '',
        manifest: LegacyJsAddonManifest.fromJson({'sourceName': 'Demo Source'}),
        manifestPath: '',
        scriptPath: '',
        enabled: true,
        order: 0,
        installedAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        lastCheckedAt: null,
        lastError: null,
      ),
    ],
  );
}

class _EpisodeRuntime extends LegacyJsRuntime {
  _EpisodeRuntime({this.count = 4}) : super(store: LegacyJsAddonStore());

  final int count;
  int streamCalls = 0;

  @override
  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async {
    streamCalls++;
    if (streamCalls == 1) {
      throw const LegacyJsAddonException(
        'The Worker could not read the source.',
      );
    }
    return LegacyJsResolvedStreams(
      addonId: addon.id,
      episode: episode,
      candidates: streamCalls == 2
          ? const []
          : const [
              LegacyJsStreamCandidate(
                title: 'Server A',
                url: 'https://example.org/a',
              ),
              LegacyJsStreamCandidate(
                title: 'Server B',
                url: 'https://example.org/b',
              ),
            ],
      raw: null,
    );
  }

  @override
  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
    bool Function()? shouldCancel,
  }) async => [
    for (int number = 1; number <= count; number++)
      LegacyJsEpisode(
        number: number.toDouble(),
        href: '${result.href}/$number',
        title: 'Fool Night · Part $number',
        image: '',
        description: '',
        duration: '26 min',
      ),
  ];
}

class _SeasonRuntime extends _EpisodeRuntime {
  int loads = 0;

  @override
  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
    bool Function()? shouldCancel,
  }) async {
    if (++loads < 3) throw const LegacyJsAddonException('Source unavailable');
    return [
      for (final season in [1, 2])
        LegacyJsEpisode(
          number: 1,
          href: '${result.href}/$season/1',
          title: 'S${season}E1',
          image: '',
          description: '',
          duration: '',
          raw: {'season': season},
        ),
    ];
  }
}

class _Downloads extends DownloadController {
  @override
  List<DownloadedEpisode> build() => [];
}

class _RemoteLibrary extends AniListLibraryNotifier {
  @override
  Future<List<AniListAnimeListFolder>> build() async => [];
}

class _LocalLibrary extends LocalLibraryController {
  @override
  List<LibraryItem> build() => [];
}

class _LanguagePriority extends LegacyJsSourceLanguageController {
  @override
  List<String> build() => ['ru'];
}

class _Preferences extends Fake implements StreamSelectionPreferenceStore {
  @override
  Future<StreamSelectionPreference?> read({
    required MediaType mediaType,
    required String mediaId,
  }) async => null;
}

/// The watch page of [_item] with [progress] episodes seen on the tracker and
/// [checkpoints] saved on this device.
Widget _watchPage({
  required LegacyJsRuntime runtime,
  required int progress,
  Map<(int, double), EpisodeProgress> checkpoints = const {},
}) => ProviderScope(
  overrides: [
    mediaDetailsProvider.overrideWith((ref, id) async => _item),
    animeEpisodeMetadataProvider.overrideWith(
      (ref, request) async => AnimeEpisodeMetadataBundle.empty,
    ),
    legacyJsAddonsProvider.overrideWith(_InstalledAddon.new),
    legacyJsSourceLanguagesProvider.overrideWith(_LanguagePriority.new),
    localLibraryProvider.overrideWith(_LocalLibrary.new),
    streamSelectionPreferenceStoreProvider.overrideWithValue(_Preferences()),
    legacyJsRuntimeProvider.overrideWith((ref) => runtime),
    legacyJsSourceSearchProvider.overrideWith(
      (ref, request) async => const LegacyJsSourceSearchBundle(
        variants: [],
        results: [_result],
        errors: [],
      ),
    ),
    downloadsProvider.overrideWith(_Downloads.new),
    mediaEpisodeProgressProvider.overrideWith(
      (ref, id) => Stream.value(checkpoints),
    ),
    anilistAnimeListProvider.overrideWith(_RemoteLibrary.new),
    anilistAnimePreviewListProvider.overrideWith((ref) async => []),
    trackerLocalAnimeLibraryProvider.overrideWith(
      (ref) async => TrackerLocalAnimeLibrary(
        folders: [
          AniListAnimeListFolder(
            name: 'Watching',
            status: AniListListStatus.current,
            entries: [
              AniListAnimeListEntry(
                id: 1,
                status: AniListListStatus.current,
                progress: progress,
                mediaItem: _item,
              ),
            ],
          ),
        ],
        pendingMutations: [],
      ),
    ),
  ],
  child: MaterialApp(
    theme: EditorialTheme.fromLegacy(AppTheme.dark()),
    locale: const Locale('en'),
    localizationsDelegates: const [AppLocalizations.delegate],
    home: const Scaffold(
      body: WatchPage(id: 'anilist:123', initialItem: _item),
    ),
  ),
);

/// The row of one episode.
Finder _row(WidgetTester tester, int number) => find.byWidget(
  tester
      .element(find.text('Episode $number'))
      .findAncestorWidgetOfExactType<InkWell>()!,
);

EpisodeProgress _seen(int seconds, {bool completed = false}) => EpisodeProgress(
  positionSeconds: seconds,
  durationSeconds: 1200,
  updatedAt: DateTime.utc(2026),
  completed: completed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'catalog.mode': 'anilist',
      'legacyAddons.enabled.v1': true,
      'legacyAddons.acknowledgedIds.v1': <String>['fixture'],
    });
  });

  testWidgets('retry one failed search and recover from a failed season list', (
    tester,
  ) async {
    const series = MediaItem(
      id: 'tmdb:tv:101',
      title: 'Demo series',
      originalTitle: 'Demo series',
      overview: '',
      type: MediaType.series,
      year: 2020,
      posterUrl: '',
      backdropUrl: '',
      rating: 8,
      genres: [],
      sourceProvider: 'TMDB',
      statusLabel: 'Returning Series',
      externalIds: {
        'tmdb': '101',
        'tmdb_adult': 'false',
        'tmdb_certification': 'TV-PG',
      },
    );
    final runtime = _SeasonRuntime();
    var searches = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mediaDetailsProvider.overrideWith((ref, id) async => series),
          legacyJsAddonsProvider.overrideWith(_InstalledAddon.new),
          legacyJsSourceLanguagesProvider.overrideWith(_LanguagePriority.new),
          localLibraryProvider.overrideWith(_LocalLibrary.new),
          streamSelectionPreferenceStoreProvider.overrideWithValue(
            _Preferences(),
          ),
          legacyJsRuntimeProvider.overrideWith((ref) => runtime),
          legacyJsSourceSearchProvider.overrideWith((ref, request) async {
            searches++;
            if (searches == 1) {
              return const LegacyJsSourceSearchBundle(
                variants: [],
                results: [],
                errors: [
                  LegacyJsSourceError(
                    addonId: 'fixture',
                    addonName: 'Demo Source',
                    message: 'HTTP 520',
                  ),
                ],
              );
            }
            return const LegacyJsSourceSearchBundle(
              variants: [],
              results: [_result],
              errors: [],
            );
          }),
        ],
        child: MaterialApp(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          home: const Scaffold(
            body: WatchPage(id: 'tmdb:tv:101', initialItem: series),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('HTTP 520'), findsOneWidget);
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(searches, 2);
    await tester.tap(find.text(_result.title));
    await tester.pumpAndSettle();
    expect(find.text('Source unavailable'), findsOneWidget);
    await tester.tap(find.text('Find Sources'));
    await tester.pumpAndSettle();
    expect(find.text('Source unavailable'), findsNothing);
    await tester.tap(find.text(_result.title));
    await tester.pumpAndSettle();
    expect(find.text('Source unavailable'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(runtime.loads, 3);
    expect(find.text('Source unavailable'), findsNothing);
    expect(find.textContaining('Season 2'), findsOneWidget);
  });

  testWidgets('a series with over a thousand episodes builds one range', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _watchPage(runtime: _EpisodeRuntime(count: 1200), progress: 1104),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(_result.title));
    await tester.pumpAndSettle();

    // The range with the next episode opens first. Only its rows exist.
    final tiles = find.byType(WatchEpisodeTile, skipOffstage: false);
    expect(find.text('1081–1120'), findsOneWidget);
    expect(find.text('Continue EP 1105'), findsOneWidget);
    expect(tiles, findsNWidgets(40));
    expect(find.text('Episode 1105', skipOffstage: false), findsOneWidget);

    await tester.tap(find.byTooltip('Previous'));
    await tester.pumpAndSettle();
    expect(find.text('1041–1080'), findsOneWidget);
    await tester.tap(find.text('1041–1080'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('1–40').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('1–40').last);
    await tester.pumpAndSettle();
    expect(find.text('Episode 1'), findsOneWidget);
    expect(tiles, findsNWidgets(40));
    expect(tester.takeException(), isNull);
  });

  for (final (watched, checkpoints, next) in [
    // Two episodes opened for a moment: nothing has been watched yet.
    (<int>[], {(1, 1.0): _seen(5), (1, 2.0): _seen(12)}, null),
    (<int>[], {(1, 1.0): _seen(600)}, null),
    ([1], {(1, 1.0): _seen(0, completed: true)}, 2),
    (
      [1],
      {
        (1, 1.0): _seen(0, completed: true),
        (1, 2.0): _seen(600),
        (1, 4.0): _seen(12),
      },
      2,
    ),
    ([1, 2, 3, 4], {(1, 4.0): _seen(0, completed: true)}, null),
  ]) {
    testWidgets('watched $watched: Continue is only on $next', (tester) async {
      tester.view.physicalSize = const Size(1280, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _watchPage(
          runtime: _EpisodeRuntime(),
          progress: 0,
          checkpoints: checkpoints,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(_result.title));
      await tester.pumpAndSettle();

      for (var number = 1; number <= 4; number++) {
        expect(
          [
            for (final label in ['Watched', 'Continue'])
              if (find
                  .descendant(
                    of: _row(tester, number),
                    matching: find.text(label),
                  )
                  .evaluate()
                  .isNotEmpty)
                label,
          ],
          [
            if (watched.contains(number)) 'Watched',
            if (number == next) 'Continue',
          ],
          reason: 'Episode $number',
        );
      }
      expect(
        find.textContaining('Continue EP'),
        next == null ? findsNothing : findsOneWidget,
      );
      // What was started still shows how far it went.
      final started = checkpoints.values.any(
        (progress) => progress.positionSeconds == 600,
      );
      expect(
        find.byType(LinearProgressIndicator),
        started ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('selecting the same episode retries a cached failure', (
    tester,
  ) async {
    final runtime = _EpisodeRuntime();
    await tester.pumpWidget(_watchPage(runtime: runtime, progress: 2));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_result.title));
    await tester.pumpAndSettle();
    for (var attempt = 1; attempt <= 3; attempt++) {
      final row = _row(tester, 3);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(runtime.streamCalls, attempt);
    }
    expect(find.byType(StreamReadySheet), findsOneWidget);
  });

  for (final (size, trackerProgress, localProgress) in [
    (const Size(358, 780), 2, 0.0),
    (const Size(1280, 900), 0, 3.0),
    (const Size(1100, 900), 0, 2.5),
  ]) {
    testWidgets('filled source and episode picker at ${size.width}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final watchedThrough = trackerProgress > 0
          ? trackerProgress
          : localProgress.floor();
      final nextEpisode = watchedThrough + 1;
      final runtime = _EpisodeRuntime();
      final theme = EditorialTheme.fromLegacy(AppTheme.dark());
      await tester.pumpWidget(
        _watchPage(
          runtime: runtime,
          progress: trackerProgress,
          checkpoints: {
            (1, 1.0): _seen(30),
            (1, nextEpisode.toDouble()): _seen(30),
            if (localProgress > 0)
              (1, localProgress): _seen(0, completed: true),
            (2, 4.0): _seen(0, completed: true),
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Find Sources'), findsOneWidget);
      final source = find.text(_result.title);
      final filled = find.byWidgetPredicate(
        (widget) =>
            widget is Material && widget.color == theme.colorScheme.surface,
      );
      expect(find.ancestor(of: source, matching: filled), findsWidgets);
      await tester.tap(source);
      await tester.pumpAndSettle();

      expect(
        find.ancestor(of: find.text('Episode 2'), matching: filled),
        findsWidgets,
      );
      expect(
        find.byTooltip('Download'),
        kIsWeb ? findsNothing : findsOneWidget,
      );
      Finder episodeBadge(int number, String label) =>
          find.descendant(of: _row(tester, number), matching: find.text(label));

      for (int number = 1; number <= watchedThrough; number++) {
        expect(episodeBadge(number, 'Watched'), findsOneWidget);
        expect(episodeBadge(number, 'Continue'), findsNothing);
      }
      expect(episodeBadge(nextEpisode, 'Continue'), findsOneWidget);
      final continueLabel = find.text('Continue EP $nextEpisode');
      expect(continueLabel.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(of: continueLabel, matching: find.byType(FilledButton)),
        findsOneWidget,
      );
      expect(
        DefaultTextStyle.of(tester.element(continueLabel)).style.fontWeight,
        FontWeight.bold,
      );
      // Neither a rejected request nor an empty response should trigger
      // automatic retries or leave the picker in its resolving state.
      await tester.tap(continueLabel);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(runtime.streamCalls, 1);
      expect(find.text('Resolving stream…'), findsNothing);
      expect(
        find.text('The Worker could not read the source.'),
        findsOneWidget,
      );
      final retry = find.text('Retry');
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(runtime.streamCalls, 2);
      expect(find.text('Resolving stream…'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(
        find.text('Demo Source did not return any playable streams.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 45));
      expect(runtime.streamCalls, 2);
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
      expect(runtime.streamCalls, 3);
      expect(find.text('Resolving stream…'), findsNothing);
      expect(find.byType(StreamReadySheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
