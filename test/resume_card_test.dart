import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/navigation/overlay_observer.dart';
import 'package:mirushin/app/router.dart' show ContinueRouteArgs;
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/core/content/content_safety_policy.dart';
import 'package:mirushin/core/content/distribution_profile.dart';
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
import 'package:mirushin/features/metadata/application/metadata_content_policy.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/mirushin_id/application/mirushin_id_controller.dart';
import 'package:mirushin/features/mirushin_id/application/portable_choice.dart';
import 'package:mirushin/features/mirushin_id/application/portable_journal.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/application/skip_markers_provider.dart';
import 'package:mirushin/features/player/data/pip_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/reader/reader_repository.dart';
import 'package:mirushin/features/tracking/application/anilist_library_provider.dart';
import 'package:mirushin/features/tracking/application/tracker_library_provider.dart';
import 'package:mirushin/features/watch/application/episode_resume.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch/application/stream_selection_preferences.dart';
import 'package:mirushin/features/watch/application/watch_session.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch/presentation/last_resume_popup.dart';
import 'package:mirushin/features/watch/presentation/resume_sheet.dart';
import 'package:mirushin/features/watch/presentation/watch_page.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/shared/models/anilist_models.dart';
import 'package:mirushin/shared/models/library_item.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/small_player.dart';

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
    bool Function()? shouldCancel,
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

/// Hold only the first lookup. A manual retry must be free to start before
/// the old request finishes, even for the exact same episode.
class _StalledStream extends _Runtime {
  final release = Completer<void>();
  int attempts = 0;
  bool Function()? cancelled;

  @override
  Future<LegacyJsResolvedStreams> extractStreams({
    required LegacyJsInstalledAddon addon,
    required LegacyJsEpisode episode,
    String? voiceover,
    bool Function()? shouldCancel,
  }) async {
    if (episode.number == 4 && ++attempts == 1) {
      cancelled = shouldCancel;
      await release.future;
    }
    return super.extractStreams(
      addon: addon,
      episode: episode,
      voiceover: voiceover,
      shouldCancel: shouldCancel,
    );
  }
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

  @override
  Future<void> save({
    required MediaType mediaType,
    required String mediaId,
    required StreamSelectionPreference preference,
  }) async {}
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

/// The account, with whatever the other devices wrote to it.
class _Account extends ChangeNotifier implements MirushinIdController {
  _Account(MediaItem item, PortableChoice choice, {ResumePoint? point}) {
    final key = resumeTitle(item).key!;
    choices[key] = choice;
    if (point != null) points[key] = point;
  }

  @override
  final Map<String, PortableChoice> choices = {};
  final points = <String, ResumePoint>{};

  @override
  PortableChoice? choice(String? key) => choices[key];
  @override
  ResumePoint? resumePoint(String? key) => points[key];
  @override
  Future<void> recordChoice(String? key, PortableChoice choice) async {
    choices[key!] = PortableChoice.parse(choice.value)!;
    notifyListeners();
  }

  @override
  bool syncing = false;
  @override
  Future<void> refreshForResume() async {}
  @override
  bool get adultEligible => false;
  @override
  bool get tmdbAdultOptIn => false;
  @override
  bool get knownMinor => false;
  @override
  bool get initializing => false;
  @override
  String? preferredSource(String? key) => null;
  @override
  Null get user => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What [choice] looks like after the way through the server.
PortableChoice _sent(ResumeChoice choice, {int percent = 0, int? minute}) =>
    PortableChoice.parse(
      choice.portable
          .at(
            minute: minute ?? PortableChoice.minuteOf(DateTime.now()) + 5,
            percent: percent,
          )
          .value,
    )!;

class _PlayerHost extends PlayerHost {
  void waitForEpisode() =>
      state = PlayerHostState(waiting: PlayerHandoff('Another title'));
}

/// Counts source searches: none may start before the card is answered.
class _Env {
  int searches = 0;
  bool catalogOffline = false;
  PlayerRouteArgs? played;
  late GoRouter router;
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
    _Account? account,
    bool signedIn = false,
    FakePlayback? playback,
    _Runtime? runtime,
    Future<void>? detailsReady,
    PlayerHost? player,
    ContentSafetyPolicy Function()? policy,
  }) async {
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final manga = item.type == MediaType.manga;
    const none = TrackerLocalAnimeLibrary(folders: [], pendingMutations: []);
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(body: page),
        ),
        GoRoute(
          path: '/other',
          builder: (_, _) => const Scaffold(body: Text('Other page')),
        ),
        if (playback != null)
          playerRoute()
        else
          GoRoute(
            path: AppRoutes.watchPlay,
            builder: (_, state) {
              played = state.extra! as PlayerRouteArgs;
              return const Scaffold(body: Text('Player'));
            },
          ),
        GoRoute(
          path: AppRoutes.watch,
          builder: (_, state) => Scaffold(
            body: WatchPage(
              id: Uri.decodeComponent(state.pathParameters['id']!),
              initialItem: (state.extra! as ContinueRouteArgs).item,
              resume: true,
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          if (player != null) playerHostProvider.overrideWith(() => player),
          if (policy != null)
            metadataContentPolicyProvider.overrideWith((_) => policy()),
          if (playback != null) ...[
            playbackControllerProvider.overrideWith(() => playback),
            watchPartyProvider.overrideWith(IdleWatchParty.new),
            pipControllerProvider.overrideWithValue(
              const UnsupportedPipController(),
            ),
            skipMarkersProvider.overrideWith((_) async => const SkipMarkers()),
          ],
          mediaDetailsProvider.overrideWith((ref, id) async {
            if (detailsReady != null) await detailsReady;
            if (catalogOffline) {
              throw StateError('AniList is temporarily unavailable');
            }
            return id == _anime.id ? _anime : item;
          }),
          if (signedIn) mirushinIdProvider.overrideWithValue(account),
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
          legacyJsRuntimeProvider.overrideWith((ref) => runtime ?? _Runtime()),
          legacyJsSourceLanguagesProvider.overrideWith(_Languages.new),
          if (account != null)
            resumeChoicesProvider.overrideWith((ref) {
              final choices = ResumeChoices(
                ref.watch(readerOwnerProvider),
                account: account,
              );
              ref.onDispose(choices.dispose);
              return choices;
            }),
          for (final search in [
            legacyJsSourceSearchProvider,
            legacyJsReaderSearchProvider,
          ])
            search.overrideWith((ref, request) async {
              searches++;
              return LegacyJsSourceSearchBundle(
                variants: const [],
                results: [
                  _match(installed, 'other'),
                  _match(installed, 'title'),
                ],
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
          builder: playback == null ? null : playerLayer(router),
        ),
      ),
    );
    await t.pumpAndSettle();
    container = ProviderScope.containerOf(
      t.element(find.byWidget(page, skipOffstage: false)),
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
    ResumeChoice stream(String name) =>
        ResumeChoice(addon: 'a', addonName: 'A', stream: name);
    expect(resumedServer(servers, stream('Ep 4 · 720p')), servers[1]);
    expect(resumedServer(servers, stream('Ep 4 · 480p')), isNull);
    expect(resumedServer([servers[0]], stream('gone')), servers[0]);
    // Another device sends a hash instead of the name.
    ResumeChoice remote(String name) =>
        latestChoice(null, _sent(stream(name)))!;
    expect(remote('Ep 4 · 720p').stream, isEmpty);
    expect(resumedServer(servers, remote('Ep 4 · 720p')), servers[1]);
    expect(resumedServer(servers, remote('Ep 4 · 480p')), isNull);
    expect(resumedServer(servers, remote('')), isNull);
  });

  group('ResumeChoices', () {
    test('keeps every field, one record per title and 60 titles', () async {
      final store = ResumeChoices('me');
      final choice = _episodeChoice();
      await store.save(MediaType.anime, 'a', _episodeChoice(number: 1));
      await store.save(MediaType.anime, 'a', choice);
      await store.save(MediaType.manga, 'a', _chapterChoice());
      final read = await store.read(MediaType.anime, 'a');
      expect(read!.saved, greaterThan(0));
      expect(read.toJson(), choice.copyWith(saved: read.saved).toJson());
      expect(
        (await store.read(MediaType.manga, 'a'))!.toJson(),
        _chapterChoice().copyWith(saved: read.saved).toJson(),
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

  group('latestChoice', () {
    final local = _episodeChoice().copyWith(saved: 29800000);

    test('the device used last decides', () {
      final later = _sent(_episodeChoice(number: 7), minute: 29800001);
      final earlier = _sent(_episodeChoice(number: 7), minute: 29799999);
      expect(latestChoice(null, null), isNull);
      expect(latestChoice(local, null), local);
      expect(latestChoice(local, earlier), local);
      expect(latestChoice(local, later)!.number, 7);
    });

    test('keeps what this device knows about the same title', () {
      final choice = latestChoice(
        local,
        _sent(_episodeChoice(number: 7, voice: 'Studio A'), minute: 29800001),
      )!;
      expect(choice.titleMissing, isFalse);
      expect(choice.addon, 'demo');
      expect(choice.match!.href, 'title');
      expect(choice.voiceover, 'Studio A');
      expect(choice.stream, isEmpty);
      expect(choice.isStream('Studio A'), isTrue);
      expect(choice.isStream('Studio B'), isFalse);
    });

    test('a choice of another addon has to be looked up', () {
      final choice = latestChoice(
        local,
        _sent(_episodeChoice(addon: 'second'), minute: 29800001),
      )!;
      expect(
        (choice.addon, choice.match, choice.titleMissing),
        ('', null, true),
      );
    });

    test('nothing sent can be read as a link or a title', () {
      final sent = _sent(_episodeChoice()).value!;
      expect(sent, isNot(contains('http')));
      expect(sent, isNot(contains('title')));
      expect(sent, isNot(contains('demo')));
      expect(sent.split('/').last, 'Studio B');
    });

    test('a chapter gets its name from its number', () {
      ResumeChoice? next(ResumeChoice choice, {int? last}) => resumeChapter(
        latestChoice(
          null,
          _sent(choice, percent: (choice.read * 100).round()),
        )!,
        trackerProgress: 0,
        last: last,
        label: (number) => 'Chapter $number',
      );
      expect(next(_chapterChoice())!.label, 'Chapter 2');
      expect(next(_chapterChoice(read: 1))!.next, 'Chapter 3');
      expect(next(_chapterChoice(read: 1), last: 2), isNull);
    });
  });

  group('Watch', () {
    const page = WatchPage(id: 'anilist:123', initialItem: _anime);

    testWidgets('goes on where another device stopped', (t) async {
      final env = _Env();
      final account = _Account(
        _anime,
        _sent(_episodeChoice(), percent: 75),
        point: (season: 1, part: 3, offset: 900),
      );
      await env.pump(t, page: page, item: _anime, tracker: 2, account: account);
      expect(find.text('Episode 3 · 5 min left'), findsOneWidget);
      expect(find.text('Demo Source'), findsOneWidget);
      expect(find.text('Studio B'), findsOneWidget);
      expect(find.text('720p'), findsOneWidget);
      expect(find.text('Stream'), findsNothing);
      expect(env.searches, 0);

      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      final bundle = env.played!.bundle;
      expect(bundle.episode.href, 'title/3');
      expect(bundle.selectedVoiceOver?.label, 'Studio B');
      expect(bundle.selectedQuality?.streamUrl, contains('Studio B/720p'));
      expect(env.searches, 1);
      expect((await env.saved(_anime))!.match!.href, 'title');
      expect(account.choices.values.single.voiceover, 'Studio B');
    });

    Future<void> frames(WidgetTester t) async {
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    for (final shrink in [false, true]) {
      testWidgets(
        'iOS auto-next survives a catalog outage and keeps the chosen stream, shrunk=$shrink',
        (t) async {
          await _remember(_anime, _episodeChoice());
          final env = _Env();
          final playback = FakePlayback();
          final runtime = _StalledStream();
          await env.pump(
            t,
            page: page,
            item: _anime,
            tracker: 2,
            playback: playback,
            runtime: runtime,
          );
          await t.tap(find.text('Continue'));
          await frames(t);
          env.catalogOffline = true;
          env.container.invalidate(mediaDetailsProvider(_anime.id));
          if (shrink) {
            playback.prepare!();
            await frames(t);
            env.container.read(playerHostProvider.notifier).shrink();
            await frames(t);
          }
          playback.end();
          await frames(t);
          await t.pump(const Duration(seconds: 5));
          await frames(t);
          expect(runtime.attempts, 1);
          if (shrink) {
            // The same prefetch must survive shrinking the player.
            runtime.release.complete();
          } else {
            // A transient failure should recover on the watch page.
            runtime.release.completeError(
              const LegacyJsAddonException('offline'),
            );
          }
          await frames(t);
          expect(runtime.attempts, shrink ? 1 : 2);
          expect(playback.loaded.map((item) => item.episodeNumber), [3, 4]);
          expect(playback.loaded.last.servers.first.url, contains('Studio B'));
          expect(playback.loaded.last.initialQualityId, '720p');
          expect(
            playback.loaded.last.startPolicy,
            PlaybackStartPolicy.forceBeginning,
          );
          expect(env.container.read(playerHostProvider).small, shrink);
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 60));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }

    for (final back in [true, false]) {
      testWidgets(
        'iOS auto-next releases a stalled stream on ${back ? "Back" : "timeout"}',
        (t) async {
          await _remember(_anime, _episodeChoice());
          final env = _Env();
          final playback = FakePlayback();
          final runtime = _StalledStream();
          await env.pump(
            t,
            page: page,
            item: _anime,
            tracker: 2,
            playback: playback,
            runtime: runtime,
          );
          final host = env.container.read(playerHostProvider.notifier);
          await t.tap(find.text('Continue'));
          await frames(t);
          expect(playback.loaded.single.episodeNumber, 3);
          host.shrink();
          await frames(t);
          host.expand();
          await frames(t);

          if (back) playback.prepare!();
          playback.end();
          await frames(t);
          await t.pump(const Duration(seconds: 5));
          await frames(t);
          expect(env.container.read(playerHostProvider).waiting, isNotNull);
          expect(runtime.attempts, 1);
          if (back) {
            await t.tap(find.byIcon(Icons.arrow_back_rounded).last);
          } else {
            await t.pump(const Duration(seconds: 55));
          }
          await frames(t);
          expect(env.container.read(playerHostProvider).active, isFalse);
          expect(
            find.text('Next episode failed'),
            back ? findsNothing : findsOneWidget,
          );

          final row = find.text('Part 4').first;
          await t.scrollUntilVisible(
            row,
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await t.tap(row);
          await frames(t);
          expect(find.byType(StreamReadySheet), findsOneWidget);
          expect(runtime.cancelled?.call(), isTrue);
          final sheet = t.widget<StreamReadySheet>(
            find.byType(StreamReadySheet),
          );
          sheet.onPlay!(sheet.bundle!);
          await frames(t);
          expect(runtime.attempts, 2);
          expect(playback.loaded.last.episodeNumber, 4);

          runtime.release.complete();
          await frames(t);
          expect(runtime.attempts, 2);
          expect(playback.loaded, hasLength(2));
          expect(env.container.read(playerHostProvider).active, isTrue);
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 60));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }

    for (final (leaves, prepared) in [
      (false, true),
      (true, true),
      (true, false),
    ]) {
      testWidgets(
        'next episodes go on in the small player: page closed=$leaves '
        'prepared=$prepared',
        (t) async {
          await _remember(_anime, _episodeChoice());
          final env = _Env();
          final playback = FakePlayback();
          await env.pump(
            t,
            page: page,
            item: _anime,
            tracker: 2,
            playback: playback,
          );
          await t.tap(find.text('Continue'));
          await frames(t);
          expect(playback.loaded.single.episodeNumber, 3);
          expect(env.container.read(playerHostProvider).small, isFalse);
          await t.binding.handlePopRoute();
          await frames(t);
          expect(env.container.read(playerHostProvider).small, isTrue);
          if (leaves) {
            env.router.go('/other');
            await frames(t);
            expect(find.byType(WatchPage), findsNothing);
          }

          for (final number in [4, 5]) {
            if (prepared) {
              playback.prepare!();
              await frames(t);
            }
            playback.end();
            await frames(t);
            await t.pump(const Duration(seconds: 5));
            await frames(t);
            final item = playback.loaded.last;
            expect(item.episodeNumber, number);
            expect(item.servers.first.url, contains('Studio B'));
            expect(item.initialQualityId, '720p');
            expect(env.container.read(playerHostProvider).small, isTrue);
            final saved = (await env.saved(_anime))!;
            expect((saved.number, saved.voiceover), (number, 'Studio B'));
          }
          expect(playback.loaded, hasLength(3));

          // The page that opened it knows where the window has got to.
          if (!leaves) {
            expect(find.byType(WatchPage), findsOneWidget);
            final row = find.text('Part 5');
            await t.scrollUntilVisible(
              row,
              300,
              scrollable: find.byType(Scrollable).first,
            );
            await t.tap(row.first);
            await frames(t);
            expect(env.container.read(playerHostProvider).small, isFalse);
            expect(playback.loaded, hasLength(3));
          }
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 10));
        },
      );
    }

    testWidgets('an episode finished elsewhere leads to the next one', (
      t,
    ) async {
      final env = _Env();
      await env.pump(
        t,
        page: page,
        item: _anime,
        account: _Account(_anime, _sent(_episodeChoice(), percent: 100)),
      );
      expect(find.text('Episode 4'), findsOneWidget);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(env.played!.bundle.episode.number, 4);
    });

    testWidgets('a title the addon does not show is chosen by hand', (t) async {
      final gone = ResumeChoice(
        addon: 'demo',
        addonName: 'Demo Source',
        match: _match('demo', 'gone'),
        number: 3,
      );
      final env = _Env();
      await env.pump(
        t,
        page: page,
        item: _anime,
        tracker: 2,
        account: _Account(_anime, _sent(gone)),
      );
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(env.played, isNull);
      expect(
        find.text('Not found in Demo Source. Choose a source.'),
        findsOneWidget,
      );
      expect(find.text('Found title'), findsWidgets);
    });

    testWidgets('without the other addon the own choice stays', (t) async {
      final other = _sent(_episodeChoice(addon: 'elsewhere', number: 9));
      final env = _Env();
      await env.pump(
        t,
        page: page,
        item: _anime,
        tracker: 2,
        account: _Account(_anime, other),
      );
      expect(find.byType(ResumeSheet), findsNothing);
      expect(env.searches, greaterThan(0));

      await t.pumpWidget(const SizedBox());
      await _remember(_anime, _episodeChoice());
      await env.pump(
        t,
        page: page,
        item: _anime,
        tracker: 2,
        account: _Account(_anime, other),
      );
      expect(find.text('Episode 3'), findsOneWidget);
      expect(find.text('Studio B'), findsOneWidget);
    });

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
      expect(find.text('Found title'), findsWidgets);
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

  group('Last title', () {
    const popup = LastResumePopup(location: AppRoutes.board);
    final stopped = {(1, 3.0): _at(754)};
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    testWidgets('its button plays the episode at once', (t) async {
      await _remember(_anime, _episodeChoice());
      final env = _Env();
      await env.pump(t, page: popup, item: _anime, checkpoints: stopped);
      expect(find.text('Continue Watching'), findsOneWidget);
      expect(find.text('Fool Night'), findsOneWidget);
      expect(find.text('Episode 3 · 12:34 / 20:00'), findsOneWidget);
      expect((env.searches, env.played), (0, null));

      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.byType(ResumeSheet), findsNothing);
      expect(find.text('Player'), findsOneWidget);
      final bundle = env.played!.bundle;
      expect(bundle.episode.href, 'title/3');
      expect(bundle.selectedVoiceOver?.label, 'Studio B');
    });

    testWidgets('another device was used later', (t) async {
      await _remember(_anime, _episodeChoice());
      final account = _Account(_manga, _sent(_chapterChoice(), percent: 44));
      final env = _Env();
      await env.pump(
        t,
        page: popup,
        item: _manga,
        tracker: 1,
        account: account,
        signedIn: true,
      );
      expect(find.text('Continue Reading'), findsOneWidget);
      expect(find.text('Paper Moon'), findsOneWidget);
      expect(find.text('Chapter 2 · 44%'), findsOneWidget);
      expect(find.byType(AddonPageReader), findsNothing);

      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.byType(ResumeSheet), findsNothing);
      expect(find.textContaining('Text c2.0'), findsWidgets);
    });

    testWidgets('waits for the account and trusts only its place', (t) async {
      await _remember(_anime, _episodeChoice(number: 1));
      final account = _Account(
        _manga,
        _sent(_chapterChoice(), minute: 1e7 ~/ 1),
      )..syncing = true;
      await _Env().pump(
        t,
        page: popup,
        item: _anime,
        tracker: 2,
        account: account,
        signedIn: true,
      );
      expect(find.text('Continue'), findsNothing);

      final key = resumeTitle(_anime).key!;
      account.choices[key] = _sent(_episodeChoice(), percent: 5);
      account.points[key] = (season: 1, part: 3, offset: 62);
      account.syncing = false;
      account.notifyListeners();
      await t.pumpAndSettle();
      // The length would only be a guess from the percent.
      expect(find.text('Episode 3 · 1:02'), findsOneWidget);
    });

    Future<void> background(WidgetTester t, Duration time) async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await t.pump(time);
      for (final state in const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await t.pumpAndSettle();
    }

    testWidgets('a closed offer returns only on a new launch', (t) async {
      await _remember(_anime, _episodeChoice());
      await _Env().pump(t, page: popup, item: _anime, checkpoints: stopped);
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
      await background(t, const Duration(minutes: 5));
      expect(find.text('Continue'), findsNothing);
      await background(t, const Duration(minutes: 31));
      expect(find.text('Continue'), findsNothing);

      await t.pumpWidget(const SizedBox());
      await _Env().pump(t, page: popup, item: _anime, checkpoints: stopped);
      expect(find.text('Continue Watching'), findsOneWidget);
    });

    testWidgets('hiding the app dismisses a visible reading offer', (t) async {
      await _remember(_manga, _chapterChoice());
      await _Env().pump(t, page: popup, item: _manga, tracker: 1);
      expect(find.text('Continue Reading'), findsOneWidget);
      await background(t, const Duration(seconds: 1));
      expect(find.text('Continue Reading'), findsNothing);
    });

    testWidgets('a player overlay permanently dismisses the offer', (t) async {
      await _remember(_anime, _episodeChoice());
      final player = _PlayerHost();
      await _Env().pump(
        t,
        page: popup,
        item: _anime,
        checkpoints: stopped,
        player: player,
      );
      expect(find.text('Continue Watching'), findsOneWidget);
      player.waitForEpisode();
      await t.pumpAndSettle();
      expect(find.text('Continue Watching'), findsNothing);
      player.close();
      await t.pumpAndSettle();
      expect(find.text('Continue Watching'), findsNothing);
    });

    testWidgets('restoring content access does not bring an offer back', (
      t,
    ) async {
      await _remember(_anime, _episodeChoice());
      final env = _Env();
      var policy = const ContentSafetyPolicy();
      await env.pump(
        t,
        page: popup,
        item: _anime,
        checkpoints: stopped,
        policy: () => policy,
      );
      expect(find.text('Continue Watching'), findsOneWidget);
      policy = const ContentSafetyPolicy(
        distribution: DistributionProfile.invalid,
      );
      env.container.invalidate(metadataContentPolicyProvider);
      await t.pumpAndSettle();
      expect(find.text('Continue Watching'), findsNothing);
      policy = const ContentSafetyPolicy();
      env.container.invalidate(metadataContentPolicyProvider);
      await t.pumpAndSettle();
      expect(find.text('Continue Watching'), findsNothing);
    });

    testWidgets('an empty launch consumes the offer across shell remounts', (
      t,
    ) async {
      final env = _Env();
      await env.pump(t, page: popup, item: _anime, checkpoints: stopped);
      expect(find.text('Continue'), findsNothing);
      env.router.go('/other');
      await t.pumpAndSettle();
      expect(find.byType(LastResumePopup), findsNothing);
      await env.container
          .read(resumeChoicesProvider)
          .save(_anime.type, _anime.id, _episodeChoice());
      env.router.go('/');
      await t.pumpAndSettle();
      expect(find.byType(LastResumePopup), findsOneWidget);
      expect(find.text('Continue'), findsNothing);
    });

    for (final action in [
      'switching tabs',
      'backgrounding',
      'opening a page',
    ]) {
      testWidgets('$action cancels a pending offer', (t) async {
        await _remember(_anime, _episodeChoice());
        final place = ValueNotifier(AppRoutes.board);
        addTearDown(place.dispose);
        final details = Completer<void>();
        final env = _Env();
        await env.pump(
          t,
          page: ValueListenableBuilder(
            valueListenable: place,
            builder: (_, location, _) => LastResumePopup(location: location),
          ),
          item: _anime,
          checkpoints: stopped,
          detailsReady: details.future,
        );
        expect(find.text('Continue'), findsNothing);
        switch (action) {
          case 'switching tabs':
            place.value = AppRoutes.library;
            await t.pumpAndSettle();
            place.value = AppRoutes.board;
            await t.pumpAndSettle();
          case 'backgrounding':
            await background(t, const Duration(seconds: 1));
          case 'opening a page':
            unawaited(env.router.push('/other'));
            await t.pumpAndSettle();
            env.router.pop();
            await t.pumpAndSettle();
        }
        details.complete();
        await t.pumpAndSettle();
        expect(find.text('Continue'), findsNothing);
      });
    }

    for (final pending in [true, false]) {
      testWidgets(
        'a nested sheet dismisses a ${pending ? "pending" : "visible"} offer',
        (t) async {
          await _remember(_anime, _episodeChoice());
          final details = pending ? Completer<void>() : null;
          await _Env().pump(
            t,
            page: Stack(
              children: [
                Navigator(
                  observers: [OverlayObserver()],
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Text('Discovery'),
                  ),
                ),
                popup,
              ],
            ),
            item: _anime,
            checkpoints: stopped,
            detailsReady: details?.future,
          );
          final offer = find.text('Continue Watching');
          expect(offer, pending ? findsNothing : findsOneWidget);
          final inner = t.element(find.text('Discovery'));
          final navigator = Navigator.of(inner);
          unawaited(
            showModalBottomSheet<void>(
              context: inner,
              builder: (_) => const Text('Filters'),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text('Filters'), findsOneWidget);
          expect(offer, findsNothing);
          navigator.pop();
          await t.pumpAndSettle();
          details?.complete();
          await t.pumpAndSettle();
          expect(offer, findsNothing);
        },
      );
    }

    testWidgets('the launch window includes time before the shell and lookup', (
      t,
    ) async {
      await _remember(_anime, _episodeChoice());
      final showShell = ValueNotifier(false);
      addTearDown(showShell.dispose);
      final details = Completer<void>();
      await _Env().pump(
        t,
        page: Consumer(
          builder: (_, ref, _) {
            LastResumePopup.startLaunchWindow(ref);
            return ValueListenableBuilder(
              valueListenable: showShell,
              builder: (_, visible, _) => visible ? popup : const SizedBox(),
            );
          },
        ),
        item: _anime,
        checkpoints: stopped,
        detailsReady: details.future,
      );
      await t.pump(const Duration(seconds: 6));
      showShell.value = true;
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 5));
      details.complete();
      await t.pumpAndSettle();
      expect(find.text('Continue'), findsNothing);
    });

    testWidgets('leaves with the page and needs something to offer', (t) async {
      final place = ValueNotifier(AppRoutes.board);
      addTearDown(place.dispose);
      Widget page() => ValueListenableBuilder(
        valueListenable: place,
        builder: (_, location, _) => LastResumePopup(location: location),
      );
      await _Env().pump(t, page: page(), item: _anime);
      expect(find.text('Continue'), findsNothing);

      await t.pumpWidget(const SizedBox());
      await _remember(_anime, _episodeChoice());
      await _Env().pump(t, page: page(), item: _anime, checkpoints: stopped);
      expect(find.text('Continue'), findsOneWidget);
      place.value = AppRoutes.library;
      await t.pumpAndSettle();
      expect(find.text('Continue'), findsNothing);

      // A title was opened by a link: the page has its own offer.
      await t.pumpWidget(const SizedBox());
      place.value = AppRoutes.mediaDetailsPath(_anime.id);
      await _Env().pump(t, page: page(), item: _anime, checkpoints: stopped);
      expect(find.text('Continue'), findsNothing);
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

    testWidgets('goes on where another device stopped', (t) async {
      final env = _Env();
      await env.pump(
        t,
        page: page,
        item: _manga,
        tracker: 1,
        account: _Account(_manga, _sent(_chapterChoice(), percent: 44)),
      );
      expect(find.text('Chapter 2 · 44%'), findsOneWidget);
      expect(find.byType(AddonPageReader), findsNothing);
      expect(env.searches, 0);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.textContaining('Text c2.0'), findsWidgets);
      expect(env.searches, 1);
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
                                    'number': i,
                                    'classification': 'general',
                                  },
                              ],
                            }
                          : path.contains('/catalog/')
                          ? {
                              'metas': [book],
                            }
                          : {
                              'pages': [
                                for (var i = 1; i <= 5; i++)
                                  {'url': 'https://demo.invalid/$i.png'},
                              ],
                              'chapterId': path.contains('c2') ? 'c2' : 'c3',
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
      AddonPageReader reader() =>
          t.widget<AddonPageReader>(find.byType(AddonPageReader));
      expect((reader().title, reader().initialPage), ('Chapter 3', 1));

      // The same from another device, where only hashes and numbers arrive.
      await t.pumpWidget(const SizedBox());
      SharedPreferences.setMockInitialValues({'catalog.mode': 'anilist'});
      await _Env().pump(
        t,
        page: page,
        item: _manga,
        network: [addon],
        transport: transport,
        account: _Account(
          _manga,
          _sent(
            ResumeChoice(
              addon: 'book',
              addonName: '',
              title: AddonMedia(book, expectedType: 'manga', extended: true),
              number: 2,
              entry: resumeEntryKey('c2'),
            ),
            percent: 60,
          ),
          point: (season: 0, part: 2, offset: 3),
        ),
      );
      expect(find.text('Chapter 2 · 60%'), findsOneWidget);
      expect(find.text('Extended books'), findsOneWidget);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect((reader().title, reader().initialPage), ('Chapter 2', 3));
    });
  });
}
