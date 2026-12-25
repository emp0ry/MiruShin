import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mirushin/app/app_routes.dart';
import 'package:mirushin/app/localization/app_localizations.dart';
import 'package:mirushin/app/theme/app_theme.dart';
import 'package:mirushin/app/theme/editorial_theme.dart';
import 'package:mirushin/features/addons/application/library_addon_identity.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/presentation/addon_catalog_page.dart';
import 'package:mirushin/features/addons/presentation/library_addon_sources_page.dart';
import 'package:mirushin/features/addons/presentation/stream_ready_sheet.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/library/application/episode_progress_provider.dart';
import 'package:mirushin/features/metadata/application/metadata_providers.dart';
import 'package:mirushin/features/metadata/data/anime_episode_metadata_client.dart';
import 'package:mirushin/features/metadata/domain/anime_episode_metadata.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/application/player_host.dart';
import 'package:mirushin/features/player/data/pip_controller.dart';
import 'package:mirushin/features/player/presentation/player_page.dart';
import 'package:mirushin/features/watch/application/resume_choice.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/small_player.dart';

const _key = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

final _title = MediaItem.fromJson({
  'id': 'anilist:123',
  'title': 'Example',
  'type': 'anime',
  'episodeCount': 3,
  'externalIds': {
    'anilist': '123',
    'shikimori': '5',
    'anilist_is_adult': 'false',
  },
});

const _series = {
  'id': 'show',
  'type': 'series',
  'name': 'Example',
  'classification': 'general',
  'videos': [
    {'id': 'show:1:1', 'title': 'Part 1', 'season': 1, 'episode': 1},
    {'id': 'show:1:2', 'title': 'Part 2', 'season': 1, 'episode': 2},
    {'id': 'show:1:3', 'title': 'Part 3', 'season': 1, 'episode': 3},
  ],
};

final _addon = NetworkAddon(
  key: _key,
  url: Uri.parse('https://video.invalid/manifest.json'),
  allowLocal: false,
  rawCapabilities: null,
  rawManifest: const {
    'id': 'org.example.video',
    'name': 'Example',
    'version': '1.0.0',
    'types': ['anime', 'series'],
    'catalogs': <Object>[],
    'resources': ['meta', 'stream'],
  },
);

class _Mappings extends AnimeEpisodeMetadataClient {
  @override
  Future<Map<String, Object?>?> fetchAniZipMappings(
    String provider,
    int id,
  ) async => {'anilistId': id};
}

class _Addons extends UniversalAddons {
  @override
  Future<List<NetworkAddon>> build() async => [_addon];
}

class _App {
  final playback = FakePlayback();
  final streams = <String>[];
  bool offline = false;
  late GoRouter router;
  late ProviderContainer container;

  PlayerHostState get state => container.read(playerHostProvider);

  Future<void> start(WidgetTester t, Widget page) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1000, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final transport = AddonTransport(
      fetch:
          (
            uri, {
            required allowLocal,
            required cancellation,
            required maxBytes,
            required accept,
          }) async {
            if (offline) throw const AddonException('offline');
            final stream = uri.path.contains('/stream/');
            if (stream) streams.add(Uri.decodeComponent(uri.path));
            return AddonPayload(
              Uint8List.fromList(
                utf8.encode(
                  jsonEncode(
                    stream
                        ? {
                            'streams': [
                              for (final voice in ['Studio A', 'Studio B'])
                                {
                                  'name': '$voice 1080p',
                                  'url': 'https://media.invalid/video.mp4',
                                },
                            ],
                          }
                        : {'meta': _series},
                  ),
                ),
              ),
            );
          },
    );
    addTearDown(transport.close);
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
        GoRoute(
          path: AppRoutes.mediaDetails,
          builder: (_, state) =>
              Scaffold(body: Text('Page of ${state.pathParameters['id']}')),
        ),
        playerRoute(),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(() => playback),
          watchPartyProvider.overrideWith(IdleWatchParty.new),
          pipControllerProvider.overrideWithValue(
            const UnsupportedPipController(),
          ),
          addonProtocolProvider.overrideWithValue(AddonProtocol(transport)),
          universalAddonsProvider.overrideWith(_Addons.new),
          addonAnimeMappingProvider.overrideWithValue(_Mappings()),
          animeEpisodeMetadataProvider.overrideWith(
            (ref, request) async => AnimeEpisodeMetadataBundle.empty,
          ),
          mediaEpisodeProgressProvider.overrideWith(
            (ref, id) => Stream.value(const {}),
          ),
        ],
        child: MaterialApp.router(
          theme: EditorialTheme.fromLegacy(AppTheme.dark()),
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          routerConfig: router,
          builder: playerLayer(router),
        ),
      ),
    );
    await _wait(t);
    container = ProviderScope.containerOf(
      t.element(find.byType(Scaffold).first),
      listen: false,
    );
  }

  Future<void> play(WidgetTester t, Finder episode) async {
    await t.tap(episode);
    await _wait(t);
    final sheet = find.byType(StreamReadySheet);
    Navigator.of(
      t.element(sheet),
    ).pop(t.widget<StreamReadySheet>(sheet).item!.servers.last);
    await _wait(t);
  }

  Future<void> finishEpisode(WidgetTester t) async {
    playback.end();
    await _wait(t);
    await t.pump(const Duration(seconds: 5));
    await _wait(t);
  }

  Future<ResumeChoice?> get saved =>
      container.read(resumeChoicesProvider).read(_title.type, _title.id);
}

Future<void> _wait(WidgetTester t) async {
  for (var frame = 0; frame < 20; frame++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => AppLocalizations.load(const Locale('en')));
  setUp(
    () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    ),
  );

  for (final (name, page, episode) in [
    (
      'library title',
      SingleChildScrollView(
        child: LibraryAddonEpisodePicker(
          item: _title,
          source: const LibraryVideoSource(_key),
          initialSeason: 1,
        ),
      ),
      (int number) => find.text('Episode $number'),
    ),
    (
      'addon title',
      AddonTitlePage(
        addon: _addon,
        preview: AddonMedia(_series, expectedType: 'series'),
        extended: false,
        watchItem: _title,
      ),
      (int number) => find.text('Part $number'),
    ),
  ]) {
    for (final leaves in [false, true]) {
      testWidgets(
        '$name: next episodes go on in the window, page closed=$leaves',
        (t) async {
          final app = _App();
          await app.start(t, page);
          await app.play(t, episode(1).first);
          expect(app.playback.loaded.single.episodeNumber, 1);
          expect(app.state.small, isFalse);

          await t.binding.handlePopRoute();
          await _wait(t);
          expect(app.state.small, isTrue);
          if (leaves) {
            app.router.go('/other');
            await _wait(t);
          }

          await app.finishEpisode(t);
          expect(app.playback.loaded.last.episodeNumber, 2);
          expect(app.playback.loaded.last.servers.first.name, contains('B'));
          expect(app.state.small, isTrue);
          expect(find.byType(StreamReadySheet), findsNothing);
          final saved = await app.saved;
          expect((saved!.number, saved.stream), (2.0, 'Studio B 1080p'));

          await app.finishEpisode(t);
          expect(app.playback.loaded.last.episodeNumber, 3);
          expect(app.playback.loaded, hasLength(3));

          // Nothing follows the last episode, and nothing is reported.
          await app.finishEpisode(t);
          expect(app.state.active, isFalse);
          expect(find.byType(PlayerPage), findsNothing);
          expect(find.text('Next episode failed'), findsNothing);
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 10));
        },
      );
    }

    testWidgets('$name: the same episode expands, another replaces it', (
      t,
    ) async {
      final app = _App();
      await app.start(t, page);
      await app.play(t, episode(1).first);
      await t.binding.handlePopRoute();
      await _wait(t);

      final asked = app.streams.length;
      await t.tap(episode(1).first);
      await _wait(t);
      expect(app.state.small, isFalse);
      expect(app.streams, hasLength(asked));
      expect(app.playback.loaded, hasLength(1));
      await t.binding.handlePopRoute();
      await _wait(t);

      await app.play(t, episode(2).first);
      expect(app.state.small, isFalse);
      expect(app.playback.log, [
        startsWith('load'),
        startsWith('stop'),
        startsWith('load'),
      ]);
      expect(app.playback.loaded.last.episodeNumber, 2);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    });

    testWidgets('$name: the title in the player leads to its page', (t) async {
      final app = _App();
      await app.start(t, page);
      await app.play(t, episode(1).first);
      await t.tap(find.byTooltip('Open title'));
      await _wait(t);
      expect(app.state.small, isTrue);
      expect(find.text('Page of anilist:123'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    });

    testWidgets('$name: an unreachable next episode is reported', (t) async {
      final app = _App();
      await app.start(t, page);
      await app.play(t, episode(1).first);
      await t.binding.handlePopRoute();
      await _wait(t);
      app.router.go('/other');
      await _wait(t);
      app.offline = true;
      await app.finishEpisode(t);
      expect(app.state.active, isFalse);
      expect(find.text('Next episode failed'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('a title only the addon knows opens in the addon', (t) async {
    final app = _App();
    await app.start(
      t,
      AddonTitlePage(
        addon: _addon,
        preview: AddonMedia(_series, expectedType: 'series'),
        extended: false,
      ),
    );
    final pages = find.byType(AddonTitlePage);
    await app.play(t, find.text('Part 1').first);

    // The page that opened the player is right below it.
    await t.tap(find.byTooltip('Open title'));
    await _wait(t);
    expect(app.state.small, isTrue);
    expect(pages, findsOneWidget);
    expect(app.router.canPop(), isFalse);

    app.router.go('/other');
    await _wait(t);
    expect(pages, findsNothing);
    app.container.read(playerHostProvider.notifier).expand();
    await _wait(t);
    await t.tap(find.byTooltip('Open title'));
    await _wait(t);
    expect(app.state.small, isTrue);
    expect(pages, findsOneWidget);
    expect(app.playback.loaded, hasLength(1));
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
