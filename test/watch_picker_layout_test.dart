import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/sora_addons_provider.dart';
import 'package:mirushin/features/addons/application/sora_source_providers.dart';
import 'package:mirushin/features/addons/data/sora_addon_store.dart';
import 'package:mirushin/features/addons/data/sora_js_runtime.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';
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

const _result = SoraSearchResult(
  addonId: 'fixture',
  addonName: 'Demo Source',
  title: 'Ночь дурака',
  image: '',
  href: 'https://example.invalid/series',
  languageCode: 'ru',
  query: 'Fool Night',
  score: 1,
);

class _InstalledAddon extends SoraAddonsController {
  @override
  SoraAddonsState build() => SoraAddonsState(
    loading: false,
    installed: [
      SoraInstalledAddon(
        id: 'fixture',
        manifestUrl: '',
        manifest: SoraAddonManifest.fromJson({'sourceName': 'Demo Source'}),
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

class _EpisodeRuntime extends SoraJsRuntime {
  _EpisodeRuntime() : super(store: SoraAddonStore());

  int streamCalls = 0;

  @override
  Future<SoraResolvedStreams> extractStreams({
    required SoraInstalledAddon addon,
    required SoraEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async {
    streamCalls++;
    if (streamCalls == 1) {
      throw const SoraAddonException('The Worker could not read the source.');
    }
    return SoraResolvedStreams(
      addonId: addon.id,
      episode: episode,
      candidates: streamCalls == 2
          ? const []
          : const [
              SoraStreamCandidate(
                title: 'Server A',
                url: 'https://example.org/a',
              ),
              SoraStreamCandidate(
                title: 'Server B',
                url: 'https://example.org/b',
              ),
            ],
      raw: null,
    );
  }

  @override
  Future<List<SoraEpisode>> extractEpisodes({
    required SoraInstalledAddon addon,
    required SoraSearchResult result,
  }) async => [
    for (int number = 1; number <= 4; number++)
      SoraEpisode(
        number: number.toDouble(),
        href: '${result.href}/$number',
        title: 'Fool Night · Part $number',
        image: '',
        description: '',
        duration: '26 min',
      ),
  ];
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

class _LanguagePriority extends SoraSourceLanguageController {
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
      final checkpoint = EpisodeProgress(
        positionSeconds: 30,
        durationSeconds: 1200,
        updatedAt: DateTime.utc(2026),
      );
      final completed = EpisodeProgress(
        positionSeconds: 0,
        updatedAt: DateTime.utc(2026),
        completed: true,
      );
      final runtime = _EpisodeRuntime();
      final theme = EditorialTheme.fromLegacy(AppTheme.dark());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mediaDetailsProvider.overrideWith((ref, id) async => _item),
            animeEpisodeMetadataProvider.overrideWith(
              (ref, request) async => AnimeEpisodeMetadataBundle.empty,
            ),
            soraAddonsProvider.overrideWith(_InstalledAddon.new),
            soraSourceLanguagesProvider.overrideWith(_LanguagePriority.new),
            localLibraryProvider.overrideWith(_LocalLibrary.new),
            streamSelectionPreferenceStoreProvider.overrideWithValue(
              _Preferences(),
            ),
            soraJsRuntimeProvider.overrideWith((ref) => runtime),
            soraSourceSearchProvider.overrideWith(
              (ref, request) async => const SoraSourceSearchBundle(
                variants: [],
                results: [_result],
                errors: [],
              ),
            ),
            downloadsProvider.overrideWith(_Downloads.new),
            mediaEpisodeProgressProvider.overrideWith(
              (ref, id) => Stream.value({
                (1, 1.0): checkpoint,
                (1, nextEpisode.toDouble()): checkpoint,
                if (localProgress > 0) (1, localProgress): completed,
                (2, 4.0): completed,
              }),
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
                        progress: trackerProgress,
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
            theme: theme,
            locale: const Locale('en'),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: const Scaffold(
              body: WatchPage(id: 'anilist:123', initialItem: _item),
            ),
          ),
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
      Finder episodeBadge(int number, String label) {
        final tile = tester
            .element(find.text('Episode $number'))
            .findAncestorWidgetOfExactType<InkWell>()!;
        return find.descendant(
          of: find.byWidget(tile),
          matching: find.text(label),
        );
      }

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
