import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/router.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/legacy_js_source_providers.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_shelf.dart';
import 'package:mirushin/features/addons/presentation/addon_page_reader.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/library/application/local_library_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/episode_resume.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch/application/stream_selection_preferences.dart';
import 'package:mirushin/features/watch/application/watch_session.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch/presentation/resume_sheet.dart';
import 'package:mirushin/features/watch/presentation/watch_page.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _anime = MediaItem(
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
  statusLabel: 'FINISHED',
  externalIds: {'anilist': '123', 'anilist_is_adult': 'false'},
  episodeCount: 12,
);

const _manga = MediaItem(
  id: 'anilist:manga:77',
  title: 'Paper Moon',
  originalTitle: 'Paper Moon',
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

LegacyJsSearchResult _match(String addon, String href) => LegacyJsSearchResult(
  addonId: addon,
  addonName: 'Demo Source',
  title: 'Found title',
  image: '',
  href: href,
  languageCode: 'en',
  query: 'Fool Night',
  score: 1,
);

class _Installed extends LegacyJsAddonsController {
  _Installed(this.id, this.type);
  final String id, type;
  @override
  LegacyJsAddonsState build() => LegacyJsAddonsState(
    loading: false,
    installed: [
      LegacyJsInstalledAddon.fromJson({
        'id': id,
        'enabled': true,
        'manifest': {
          'sourceName': 'Demo Source',
          'type': type,
          'scriptUrl': 'demo.js',
          'baseUrl': 'https://library.example.org/',
        },
      }),
    ],
  );
}

class _Runtime extends LegacyJsRuntime {
  _Runtime() : super(store: LegacyJsAddonStore());

  @override
  Future<List<LegacyJsEpisode>> extractEpisodes({
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult result,
  }) async => [
    for (var number = 1; number <= 12; number++)
      LegacyJsEpisode(
        number: number.toDouble(),
        href: '${result.href}/$number',
        title: 'Part $number',
        image: '',
        description: '',
        duration: '',
      ),
  ];

  @override
  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async => LegacyJsResolvedStreams(
    addonId: addon.id,
    episode: episode,
    candidates: [
      for (final voice in ['Studio A', 'Studio B'])
        for (final quality in ['1080p', '720p'])
          LegacyJsStreamCandidate(
            title: '$voice $quality',
            url: 'https://example.org/$voice/$quality.mp4',
            voiceover: voice,
            raw: {'quality': quality},
          ),
    ],
    raw: null,
  );

  @override
  Future<Object?> readResource(
    LegacyJsInstalledAddon addon,
    String href, {
    required bool pages,
  }) async => pages
      ? {
          'paragraphs': [for (var i = 0; i < 40; i++) 'Text $href.$i ' * 40],
        }
      : [
          for (var i = 1; i <= 5; i++)
            {'number': i, 'id': 'c$i', 'name': 'Part $i'},
        ];
}

class _Network extends UniversalAddons {
  _Network(this.addons);
  final List<NetworkAddon> addons;
  @override
  Future<List<NetworkAddon>> build() async => addons;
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

class _Languages extends LegacyJsSourceLanguageController {
  @override
  List<String> build() => ['en'];
}

class _Preferences extends Fake implements StreamSelectionPreferenceStore {
  @override
  Future<StreamSelectionPreference?> read({
    required MediaType mediaType,
    required String mediaId,
  }) async => null;
}

EpisodeProgress _at(int position, {int day = 1, bool completed = false}) =>
    EpisodeProgress(
      positionSeconds: position,
      durationSeconds: 1200,
      updatedAt: DateTime.utc(2026, 1, day),
      completed: completed,
    );

TrackerLocalAnimeLibrary _tracked(MediaItem item, int progress) =>
    TrackerLocalAnimeLibrary(
      folders: [
        AniListAnimeListFolder(
          name: 'Current',
          status: AniListListStatus.current,
          entries: [
            AniListAnimeListEntry(
              id: 1,
              status: AniListListStatus.current,
              progress: progress,
              mediaItem: item,
            ),
          ],
        ),
      ],
      pendingMutations: const [],
    );

/// Counts source searches: none may start before the card is answered.
class _Env {
  int searches = 0;
  PlayerRouteArgs? played;
  late ProviderContainer container;

  Future<void> pump(
    WidgetTester t, {
    required Widget page,
    required MediaItem item,
    int tracker = 0,
    Map<(int, double), EpisodeProgress> checkpoints = const {},
    String installed = 'demo',
    List<NetworkAddon> network = const [],
    AddonTransport? transport,
  }) async {
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final manga = item.type == MediaType.manga;
    const none = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(body: page),
        ),
        GoRoute(
          path: AppRoutes.watchPlay,
          builder: (_, state) {
            played = state.extra! as PlayerRouteArgs;
            return const Scaffold(body: Text('Player'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          mediaDetailsProvider.overrideWith((ref, id) async => item),
          animeEpisodeMetadataProvider.overrideWith(
            (ref, request) async => AnimeEpisodeMetadataBundle.empty,
          ),
          readerRepositoryProvider.overrideWithValue(null),
          universalAddonsProvider.overrideWith(() => _Network(network)),
          if (transport != null)
            addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
          legacyJsAddonsProvider.overrideWith(
            () => _Installed(installed, manga ? 'manga' : 'anime'),
          ),
          legacyJsRuntimeProvider.overrideWith((ref) => _Runtime()),
          legacyJsSourceLanguagesProvider.overrideWith(_Languages.new),
          legacyJsSourceSearchProvider.overrideWith((ref, request) async {
            searches++;
            return LegacyJsSourceSearchBundle(
              variants: const [],
              results: [_match(installed, 'title')],
              errors: const [],
            );
          }),
          localLibraryProvider.overrideWith(_LocalLibrary.new),
          downloadsProvider.overrideWith(_Downloads.new),
          anilistAnimeListProvider.overrideWith(_RemoteLibrary.new),
          trackerLocalAnimeLibraryProvider.overrideWith(
            (_) async => manga ? none : _tracked(item, tracker),
          ),
          trackerLocalMangaLibraryProvider.overrideWith(
            (_) async => manga ? _tracked(item, tracker) : none,
          ),
          streamSelectionPreferenceStoreProvider.overrideWithValue(
            _Preferences(),
          ),
          mediaEpisodeProgressProvider.overrideWith(
            (ref, id) => Stream.value(checkpoints),
          ),
        ],
        child: MaterialApp.router(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          routerConfig: router,
        ),
      ),
    );
    await t.pumpAndSettle();
    container = ProviderScope.containerOf(
      t.element(find.byType(page.runtimeType, skipOffstage: false)),
      listen: false,
    );
  }

  Future<ResumeChoice?> saved(MediaItem item) =>
      container.read(resumeChoicesProvider).read(item.type, item.id);
}

/// Writes [choice] the way the app does, under the owner of a fresh profile.
Future<void> _remember(MediaItem item, ResumeChoice choice) async {
  final container = ProviderContainer();
  await container.read(resumeChoicesProvider).save(item.type, item.id, choice);
  container.dispose();
}

ResumeChoice _episodeChoice({
  double number = 3,
  String voice = 'Studio B',
  String addon = 'demo',
}) => ResumeChoice(
  addon: addon,
  addonName: 'Demo Source',
  match: _match(addon, 'title'),
  number: number,
  entry: legacyJsEntryKey('title/${number.toInt()}'),
  stream: voice,
  voiceover: voice,
  quality: '720p',
);

ResumeChoice _chapterChoice({
  int number = 2,
  double read = .25,
  String next = 'Part 3',
}) => ResumeChoice(
  addon: 'demo',
  addonName: 'Demo Source',
  match: _match('demo', 'title'),
  number: number.toDouble(),
  entry: resumeEntryKey('c$number'),
  label: 'Part $number',
  page: 9,
  pages: 40,
  read: read,
  text: true,
  next: next,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'catalog.mode': 'anilist',
      'legacyAddons.enabled.v1': true,
      'legacyAddons.acknowledgedIds.v1': <String>['demo'],
      LegacyJsNames.sourceLanguagesKey: <String>['en'],
    }),
  );

  group('resumeEpisode', () {
    EpisodeResume? find(
      Map<(int, double), EpisodeProgress> checkpoints, {
      int tracker = 0,
      double? last,
      int? available = 12,
    }) => resumeEpisode(
      checkpoints: checkpoints,
      trackerProgress: tracker,
      last: last,
      available: available,
    );

    test('goes on with the unfinished episode, then with the next one', () {
      expect(find({(1, 4.0): _at(700)}, tracker: 3)?.number, 4);
      expect(find({(1, 4.0): _at(700)}, tracker: 3)?.progress, isNotNull);
      expect(find({(1, 4.0): _at(0, completed: true)})?.number, 5);
      expect(find({}, tracker: 3), (number: 4.0, progress: null));
      expect(find({})?.number, 1);
    });

    test('ignores episodes the tracker already counts as watched', () {
      expect(find({(1, 2.0): _at(700)}, tracker: 5)?.number, 6);
      expect(find({(2, 6.0): _at(700)}, tracker: 5)?.progress, isNull);
    });

    test('offers nothing past the last aired episode', () {
      expect(find({}, tracker: 5, available: 5), isNull);
      expect(find({}, tracker: 5, available: null)?.number, 6);
    });

    test('follows a rewatch only when it is newer', () {
      Map<(int, double), EpisodeProgress> watched(int day) => {
        (1, 2.0): _at(0, day: day, completed: true),
        (1, 12.0): _at(0, day: 5, completed: true),
      };
      expect(find(watched(9), tracker: 12, last: 2)?.number, 3);
      expect(find(watched(1), tracker: 12, last: 2), isNull);
      expect(find({(1, 2.0): _at(300)}, tracker: 12, last: 2)?.number, 2);
    });

    test('a special is offered only while it is unfinished', () {
      expect(find({(1, 0.0): _at(300)}, last: 0)?.number, 0);
      expect(find({}, last: 0), isNull);
    });
  });

  group('resumeChapter', () {
    ResumeChoice? next(ResumeChoice choice, int tracker, {int? last}) =>
        resumeChapter(
          choice,
          trackerProgress: tracker,
          last: last,
          label: (number) => 'Chapter $number',
        );

    test('keeps the place unless the tracker is ahead', () {
      final choice = _chapterChoice();
      expect(next(choice, 2), same(choice));
      final ahead = next(choice, 7)!;
      expect((ahead.label, ahead.number, ahead.entry), ('Chapter 8', 8, ''));
      expect(ahead.match, same(choice.match));
      expect(next(choice, 7, last: 7), isNull);
    });

    test('a finished chapter needs a next one', () {
      expect(next(_chapterChoice(read: 1), 2), isNotNull);
      expect(next(_chapterChoice(read: 1, next: ''), 2), isNull);
    });
  });

  test('resumedServer finds the stream of another episode', () {
    MediaServer server(String name) =>
        MediaServer(id: name, name: name, sourceName: '', url: '');
    final servers = [server('Ep 5 · 1080p'), server('Ep 5 · 720p')];
    expect(resumedServer(servers, 'Ep 4 · 720p'), servers[1]);
    expect(resumedServer(servers, 'Ep 4 · 480p'), isNull);
    expect(resumedServer([servers[0]], 'gone'), servers[0]);
  });

  group('ResumeChoices', () {
    test('keeps every field, one record per title and 60 titles', () async {
      final store = ResumeChoices('me');
      final choice = _episodeChoice();
      await store.save(MediaType.anime, 'a', _episodeChoice(number: 1));
      await store.save(MediaType.anime, 'a', choice);
      await store.save(MediaType.manga, 'a', _chapterChoice());
      final read = await store.read(MediaType.anime, 'a');
      expect(read!.toJson(), choice.toJson());
      expect(
        (await store.read(MediaType.manga, 'a'))!.toJson(),
        _chapterChoice().toJson(),
      );
      expect(await ResumeChoices('other').read(MediaType.anime, 'a'), isNull);

      for (var i = 0; i < 60; i++) {
        await store.save(MediaType.anime, '$i', choice);
      }
      expect(await store.read(MediaType.anime, 'a'), isNull);
      expect(await store.read(MediaType.anime, '0'), isNotNull);
    });

    test('never stores a link to a stream', () async {
      await ResumeChoices('me').save(MediaType.anime, 'a', _episodeChoice());
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('${ResumeChoices.keyPrefix}me'),
        isNot(contains('http')),
      );
    });

    test('damaged data reads as nothing', () async {
      for (final raw in ['{', '7', '[7, {"id": "anime:a"}]']) {
        SharedPreferences.setMockInitialValues({
          '${ResumeChoices.keyPrefix}me': raw,
        });
        final store = ResumeChoices('me');
        expect(await store.read(MediaType.anime, 'a'), isNull);
        await store.save(MediaType.anime, 'a', _episodeChoice());
        expect(await store.read(MediaType.anime, 'a'), isNotNull);
      }
    });

    test('a stream changed in the player is remembered', () async {
      final store = ResumeChoices('me');
      await store.save(MediaType.anime, 'a', _episodeChoice());
      await store.updateStream(
        MediaType.anime,
        'a',
        source: 'Demo Source',
        stream: 'Studio A',
        voiceover: 'Studio A',
        quality: '1080p',
      );
      final read = (await store.read(MediaType.anime, 'a'))!;
      expect(
        (read.stream, read.voiceover, read.quality, read.number),
        ('Studio A', 'Studio A', '1080p', 3),
      );
    });
  });

  group('Watch', () {
    const page = WatchPage(id: 'anilist:123', initialItem: _anime);

    testWidgets('continue opens the same voiceover without questions', (
      t,
    ) async {
      await _remember(_anime, _episodeChoice());
      final env = _Env();
      await env.pump(
        t,
        page: page,
        item: _anime,
        tracker: 2,
        checkpoints: {(1, 3.0): _at(900)},
      );
      expect(find.byType(ResumeSheet), findsOneWidget);
      expect(find.text('Episode 3 · 5 min left'), findsOneWidget);
      expect(find.text('Studio B'), findsOneWidget);
      expect(find.text('720p'), findsOneWidget);
      expect(env.searches, 0);

      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.text('Player'), findsOneWidget);
      expect(find.byType(StreamReadySheet), findsNothing);
      final bundle = env.played!.bundle;
      expect(bundle.episode.number, 3);
      expect(bundle.selectedVoiceOver?.label, 'Studio B');
      expect(bundle.selectedQuality?.streamUrl, contains('Studio B/720p'));
      expect(env.searches, 0);
    });

    testWidgets('a finished episode leads to the next one', (t) async {
      await _remember(_anime, _episodeChoice());
      final env = _Env();
      await env.pump(t, page: page, item: _anime, tracker: 3);
      expect(find.text('Episode 4'), findsOneWidget);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(env.played!.bundle.episode.number, 4);
      expect((await env.saved(_anime))!.number, 4);
    });

    testWidgets('choosing by hand opens the usual sources', (t) async {
      await _remember(_anime, _episodeChoice());
      final env = _Env();
      await env.pump(t, page: page, item: _anime, tracker: 2);
      await t.tap(find.text('Choose manually'));
      await t.pumpAndSettle();
      expect(find.byType(ResumeSheet), findsNothing);
      expect(env.searches, greaterThan(0));
      expect(find.text('Found title'), findsOneWidget);
      expect(env.played, isNull);
    });

    testWidgets('a voiceover that is gone opens the stream choice', (t) async {
      await _remember(_anime, _episodeChoice(voice: 'Studio C'));
      final env = _Env();
      await env.pump(t, page: page, item: _anime, tracker: 2);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(env.played, isNull);
      expect(find.byType(StreamReadySheet), findsOneWidget);
    });

    testWidgets('no card without a choice, an addon or episodes', (t) async {
      final env = _Env();
      await env.pump(t, page: page, item: _anime, tracker: 2);
      expect(find.byType(ResumeSheet), findsNothing);
      expect(env.searches, greaterThan(0));

      await t.pumpWidget(const SizedBox());
      await _remember(_anime, _episodeChoice(addon: 'removed'));
      await env.pump(t, page: page, item: _anime, tracker: 2);
      expect(find.byType(ResumeSheet), findsNothing);

      await t.pumpWidget(const SizedBox());
      await _remember(_anime, _episodeChoice());
      await env.pump(t, page: page, item: _anime, tracker: 12);
      expect(find.byType(ResumeSheet), findsNothing);
    });
  });

  testWidgets('a stream and its voiceover are chosen together', (t) async {
    NormalizedStreamBundle? played;
    const servers = [
      NormalizedServer(id: '0', title: 'A', streamUrl: 'a', voiceoverId: 'A'),
      NormalizedServer(id: '1', title: 'B', streamUrl: 'b', voiceoverId: 'B'),
    ];
    final bundle = NormalizedStreamBundle(
      addonId: 'demo',
      episode: const LegacyJsEpisode(
        number: 1,
        href: '1',
        title: '',
        image: '',
        description: '',
        duration: '',
      ),
      selectedServer: servers.first,
      availableServers: servers,
      selectedVoiceOver: const NormalizedVoiceOver(id: 'A', label: 'Voice A'),
      availableVoiceOvers: const [
        NormalizedVoiceOver(id: 'A', label: 'Voice A'),
        NormalizedVoiceOver(id: 'B', label: 'Voice B'),
      ],
      streamType: '',
    );
    await t.pumpWidget(
      MaterialApp(
        theme: EditorialTheme.fromLegacy(AppTheme.dark()),
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(
          body: StreamReadySheet(bundle: bundle, onPlay: (b) => played = b),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Voice B'));
    await t.pumpAndSettle();
    await t.tap(find.text('Play'));
    expect(played!.selectedServer.streamUrl, 'b');
    await t.tap(find.text('A'));
    await t.pumpAndSettle();
    await t.tap(find.text('Play'));
    expect(played!.selectedServer.streamUrl, 'a');
    expect(played!.selectedVoiceOver?.label, 'Voice A');
  });

  group('Read', () {
    const page = LibraryAddonReadingSourcesPage(item: _manga);

    testWidgets('continue opens the chapter and remembers the place', (
      t,
    ) async {
      await _remember(_manga, _chapterChoice());
      final env = _Env();
      await env.pump(t, page: page, item: _manga, tracker: 1);
      expect(find.byType(ResumeSheet), findsOneWidget);
      expect(find.text('Continue Reading'), findsOneWidget);
      expect(find.text('Part 2 · 25%'), findsOneWidget);
      expect(find.byType(AddonPageReader), findsNothing);

      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsOneWidget);
      expect(find.textContaining('Text c2.0'), findsWidgets);
      await t.fling(find.byType(AddonPageReader), const Offset(0, -900), 3000);
      await t.pumpAndSettle();
      await t.tapAt(const Offset(200, 450));
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      final saved = (await env.saved(_manga))!;
      expect((saved.label, saved.next, saved.text), ('Part 2', 'Part 3', true));
      expect(saved.read, inExclusiveRange(0, 1));

      // Going between the tabs must not open the chapter again.
      await t.tap(find.text('Find Sources'));
      await t.pumpAndSettle();
      await t.tap(find.text('Choose Chapter'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsNothing);
    });

    testWidgets('a finished chapter leads to the next one', (t) async {
      await _remember(_manga, _chapterChoice(read: 1));
      await _Env().pump(t, page: page, item: _manga, tracker: 2);
      expect(find.text('Part 3'), findsOneWidget);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.textContaining('Text c3.0'), findsWidgets);
    });

    testWidgets('chapters read elsewhere move the offer on', (t) async {
      await _remember(_manga, _chapterChoice());
      await _Env().pump(t, page: page, item: _manga, tracker: 4);
      expect(find.text('Chapter 5'), findsOneWidget);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.textContaining('Text c5.0'), findsWidgets);
    });

    testWidgets('choosing by hand opens the usual sources', (t) async {
      await _remember(_manga, _chapterChoice());
      await _Env().pump(t, page: page, item: _manga);
      await t.tap(find.text('Choose manually'));
      await t.pumpAndSettle();
      expect(find.byType(AddonPageReader), findsNothing);
      expect(find.text('Search language priority'), findsOneWidget);
    });

    testWidgets('a network addon continues the same way', (t) async {
      const book = {
        'id': 'one',
        'name': 'Paper Moon · English',
        'type': 'manga',
        'classification': 'general',
      };
      final requests = <String>[];
      final transport = AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async {
              final path = uri.path;
              requests.add(path);
              if (path.endsWith('.png')) {
                return AddonPayload(
                  base64Decode(
                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPgqmgHAAGZAQqWcLk1AAAAAElFTkSuQmCC',
                  ),
                  contentType: 'image/png',
                );
              }
              return AddonPayload(
                Uint8List.fromList(
                  utf8.encode(
                    jsonEncode(
                      path.contains('/meta/')
                          ? {'meta': book}
                          : path.contains('/chapters/')
                          ? {
                              'chapters': [
                                for (var i = 1; i < 5; i++)
                                  {
                                    'id': 'c$i',
                                    'name': 'Chapter $i',
                                    'classification': 'general',
                                  },
                              ],
                            }
                          : {
                              'pages': [
                                for (var i = 1; i <= 5; i++)
                                  {'url': 'https://demo.invalid/$i.png'},
                              ],
                              'chapterId': 'c3',
                              'classification': 'general',
                            },
                    ),
                  ),
                ),
              );
            },
      );
      addTearDown(transport.close);
      final addon = NetworkAddon(
        key: 'book',
        url: Uri.parse('https://demo.invalid/manifest.json'),
        allowLocal: false,
        rawManifest: const {
          'id': 'qa.book',
          'version': '1.0.0',
          'name': 'Extended books',
          'types': ['manga'],
          'resources': ['catalog', 'meta'],
          'catalogs': [],
        },
        rawCapabilities: const {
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
      );
      await _remember(
        _manga,
        ResumeChoice(
          addon: 'book',
          addonName: 'Extended books',
          title: AddonMedia(book, expectedType: 'manga', extended: true),
          extended: true,
          entry: resumeEntryKey('c3'),
          label: 'Chapter 3',
          page: 1,
          pages: 5,
          read: .4,
          next: 'Chapter 4',
        ),
      );
      await _Env().pump(
        t,
        page: page,
        item: _manga,
        network: [addon],
        transport: transport,
      );
      expect(find.text('Chapter 3 · page 2 of 5'), findsOneWidget);
      expect(find.text('Extended books\nPaper Moon · English'), findsOneWidget);
      expect(requests, isEmpty);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      final reader = t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect((reader.title, reader.initialPage), ('Chapter 3', 1));
    });
  });
}
