import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/deep_links/mirushin_deep_link.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/application/addon_capabilities.dart';
import 'package:mirushin/features/addons/application/addon_chapter.dart';
import 'package:mirushin/features/addons/application/addon_playback.dart';
import 'package:mirushin/features/addons/application/legacy_addon_access.dart';
import 'package:mirushin/features/addons/application/universal_addons.dart';
import 'package:mirushin/features/addons/data/addon_transport.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_protocol.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/addons/protocol/media_identity.dart';
import 'package:mirushin/features/player/domain/video_segments.dart';
import 'package:shared_preferences/shared_preferences.dart';

const AddonJson _manifest = {
  'id': 'org.example.video',
  'name': 'Mock video addon',
  'version': '1.0.0',
  'description': 'Deterministic fixture',
  'types': ['movie'],
  'resources': [
    'meta',
    'stream',
    {
      'name': 'subtitles',
      'types': ['movie'],
    },
  ],
  'idPrefixes': ['mock:'],
  'catalogs': [
    {
      'id': 'all',
      'type': 'movie',
      'name': 'Library',
      'extra': [
        {'name': 'search'},
        {'name': 'skip'},
      ],
    },
  ],
};

const AddonJson _capabilities = {
  'namespace': 'org.mirushin.addon',
  'version': 1,
  'capabilities': {'streamDetails': 1, 'reader': 1, 'timing': 2},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'details of a series with over a thousand episodes are accepted',
    () async {
      final details = {
        'meta': {
          'id': 'mock:long',
          'type': 'series',
          'name': 'Long series',
          'classification': 'general',
          'videos': [
            for (var n = 1; n <= 1200; n++)
              {
                'id': 'mock:long:1:$n',
                'title': 'Episode $n',
                'overview': 'Описание ' * 200,
              },
          ],
        },
      };
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(details)));
      expect(bytes.length, greaterThan(3 * 1024 * 1024));
      AddonTransport transport(Uint8List reply) => AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async => AddonPayload(reply),
      );
      Future<AddonJson> read(Uint8List reply) => transport(reply).json(
        Uri.parse('https://addon.example.test/meta/series/mock.json'),
        allowLocal: false,
        cancellation: AddonCancellation(),
      );
      final media = AddonMedia(
        (await read(bytes))['meta']! as AddonJson,
        expectedType: 'series',
      );
      expect(media.videos, hasLength(1200));
      await expectLater(
        read(Uint8List(8 * 1024 * 1024 + 1)),
        throwsA(isA<AddonException>()),
      );
    },
  );

  test(
    'stream-only sources resolve independently of empty and failed sources',
    () async {
      NetworkAddon source(String key, String resource) => NetworkAddon(
        key: key,
        url: Uri.parse('https://$key.example.test/manifest.json'),
        rawManifest: {
          ..._manifest,
          'resources': [resource],
        },
        rawCapabilities: null,
        allowLocal: false,
      );
      final contacts = <String>[];
      final protocol = AddonProtocol(
        AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                final name = uri.host.split('.').first;
                contacts.add(name);
                if (name == 'failed') {
                  throw const AddonException('fixture unavailable');
                }
                return AddonPayload(
                  Uint8List.fromList(
                    utf8.encode(
                      jsonEncode({
                        'streams': name == 'works'
                            ? [
                                {'url': 'https://media.example.test/video.mp4'},
                              ]
                            : [],
                      }),
                    ),
                  ),
                );
              },
        ),
      );
      final works = source('works', 'stream');
      final playback = AddonPlayback(protocol, [
        source('catalog', 'catalog'),
        source('failed', 'stream'),
        source('empty', 'stream'),
        works,
      ], AddonCancellation());
      final media = AddonMedia({
        'id': 'mock:title',
        'classification': 'general',
        'name': 'Fixture',
        'type': 'movie',
      }, expectedType: 'movie');
      const episode = AddonEpisode('mock:title', 'Fixture', 1, 1, {});
      final mixed = await playback.resolve(works, media, episode);
      expect(contacts, unorderedEquals(['failed', 'empty', 'works']));
      expect(mixed.compatibleSources, 3);
      expect(mixed.failedSources, 1);
      expect(mixed.item!.servers, hasLength(1));
      final empty = await playback.resolve(
        works,
        media,
        episode,
        preferredAddonKey: 'empty',
      );
      expect(empty.item, isNull);
      expect(empty.failedSources, 0);
      final failed = await playback.resolve(
        works,
        media,
        episode,
        preferredAddonKey: 'failed',
      );
      expect(failed.item, isNull);
      expect(failed.failedSources, 1);
    },
  );

  test(
    'closing addon transport cancels all active callers and prevents new work',
    () async {
      final transport = AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) async {
              await cancellation.cancelled;
              cancellation.check();
              throw StateError('Expected cancellation');
            },
      );
      final uri = Uri.parse('https://fixture.example.test/manifest.json');
      final scope = AddonCancellation();
      final pending = [
        transport.json(uri, allowLocal: false, cancellation: scope),
        transport.json(uri, allowLocal: false, cancellation: scope),
      ];
      final checks = pending
          .map(
            (request) => expectLater(request, throwsA(isA<AddonException>())),
          )
          .toList();
      transport.close();
      await Future.wait(checks);
      expect(scope.isCancelled, isTrue);
      await expectLater(
        transport.json(
          uri,
          allowLocal: false,
          cancellation: AddonCancellation(),
        ),
        throwsA(isA<AddonException>()),
      );
    },
  );

  test(
    'reading, video and supplemental capabilities route independently',
    () async {
      NetworkAddon addon(
        List<String> types,
        List<String> resources,
        AddonJson? capabilities,
      ) => NetworkAddon(
        key: 'test',
        url: Uri.parse('https://fixtures.example/manifest.json'),
        rawManifest: {
          ..._manifest,
          'types': types,
          'resources': resources,
          'catalogs': [],
        },
        rawCapabilities: capabilities,
        allowLocal: false,
      );
      final video = addon(['movie', 'manga'], ['stream'], null);
      final reader = addon(['manhwa'], ['meta'], {
        ..._capabilities,
        'capabilities': {'reader': 1},
      });
      final timing = addon(['movie'], ['subtitles'], {
        ..._capabilities,
        'capabilities': {'timing': 1},
      });
      final mixed = addon(
        ['anime', 'manhwa'],
        ['stream', 'meta'],
        _capabilities,
      );
      final wrongReaderType = addon(['movie'], ['meta'], _capabilities);
      expect(video.canStream('movie'), isTrue);
      expect(video.canStream('manga'), isFalse);
      expect(video.canRead('manga'), isFalse);
      expect(reader.canRead('manhwa'), isTrue);
      expect(reader.canRead('manga'), isFalse);
      expect(reader.canStream('manhwa'), isFalse);
      expect(mixed.canRead('manhwa'), isTrue);
      expect(mixed.canStream('anime'), isTrue);
      expect(mixed.withEnabled(false).canStream('anime'), isFalse);
      expect(
        wrongReaderType.supportedCapabilities,
        isNot(contains(AddonCapability.reading)),
      );
      expect(timing.supportedCapabilities, {
        AddonCapability.subtitles,
        AddonCapability.timing,
      });
      expect(timing.canStream('movie'), isFalse);
      final manga = AddonMedia({
        'id': 'mock:manga',
        'type': 'manga',
        'name': 'Mock',
        'videos': [
          {'id': 'mock:wrong-video'},
        ],
      }, expectedType: 'manga');
      final protocol = AddonProtocol(
        AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                fail('Media types must be checked before the network request.');
              },
        ),
      );
      const episode = AddonEpisode('mock:wrong-video', 'Mock', 1, 1, {});
      expect(AddonEpisode.fromMedia(manga), isEmpty);
      await expectLater(
        AddonPlayback(protocol, [
          video,
          reader,
        ], AddonCancellation()).resolve(video, manga, episode),
        throwsA(isA<AddonException>()),
      );
      await expectLater(
        addonChapterPages(
          AddonLibrary(protocol, video, AddonCancellation()),
          manga,
          '1',
        ),
        throwsA(isA<AddonException>()),
      );
    },
  );

  test(
    'a slow response cannot repopulate refreshed or cleared addon JSON',
    () async {
      final requests = <Completer<AddonPayload>>[];
      final transport = AddonTransport(
        fetch:
            (
              uri, {
              required allowLocal,
              required cancellation,
              required maxBytes,
              required accept,
            }) {
              final request = Completer<AddonPayload>();
              requests.add(request);
              return request.future;
            },
      );
      AddonPayload payload(
        String title, {
        String cacheControl = 'max-age=60',
      }) => AddonPayload(
        Uint8List.fromList(utf8.encode(jsonEncode({'title': title}))),
        cacheControl: cacheControl,
      );
      final uri = Uri.https('addon.example', '/catalog.json');
      Future<AddonJson> read({bool refresh = false}) => transport.json(
        uri,
        allowLocal: false,
        cancellation: AddonCancellation(),
        refresh: refresh,
      );

      final old = read();
      final refreshed = read(refresh: true);
      requests[1].complete(payload('fresh', cacheControl: 'no-store'));
      expect((await refreshed)['title'], 'fresh');
      requests[0].complete(payload('old'));
      expect((await old)['title'], 'old');

      final afterRefresh = read();
      expect(requests, hasLength(3));
      transport.clearCache();
      requests[2].complete(payload('before clear'));
      expect((await afterRefresh)['title'], 'before clear');

      final afterClear = read();
      expect(requests, hasLength(4));
      requests[3].complete(payload('after clear'));
      expect((await afterClear)['title'], 'after clear');
      expect((await read())['title'], 'after clear');
      expect(requests, hasLength(4));
    },
  );

  test(
    'download retry refreshes signed streams and requires one exact file',
    () async {
      AddonJson stream(
        String ticket, {
        bool allowed = true,
        String hash = 'abcd1234abcd1234',
      }) => {
        'url': 'https://media.example.test/video.mp4?ticket=$ticket',
        'behaviorHints': {
          'videoHash': hash,
          'videoSize': 330000,
          'downloadAllowed': allowed,
        },
      };
      var streams = [stream('expired')];
      var streamRequests = 0;
      final protocol = AddonProtocol(
        AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                final AddonJson body;
                String? cacheControl;
                if (uri.path.startsWith('/stream/')) {
                  streamRequests++;
                  body = {'streams': streams};
                  cacheControl = streamRequests == 1
                      ? 'max-age=300'
                      : 'no-store';
                } else if (uri.path.startsWith('/meta/')) {
                  body = {
                    'meta': {
                      'id': 'mock:movie',
                      'classification': 'general',
                      'type': 'movie',
                      'name': 'Movie',
                    },
                  };
                } else {
                  body = {};
                }
                return AddonPayload(
                  Uint8List.fromList(utf8.encode(jsonEncode(body))),
                  cacheControl: cacheControl,
                );
              },
        ),
      );
      final addon = NetworkAddon(
        key: 'a' * 64,
        url: Uri.https('addon.example.test', '/manifest.json'),
        rawManifest: _manifest,
        rawCapabilities: null,
        allowLocal: false,
      );
      final playback = AddonPlayback(protocol, [addon], AddonCancellation());
      final movie = AddonMedia({
        'id': 'mock:movie',
        'classification': 'general',
        'type': 'movie',
        'name': 'Movie',
      }, expectedType: 'movie');
      const episode = AddonEpisode('mock:movie', 'Movie', 1, 1, {});
      final original = (await playback.resolve(
        addon,
        movie,
        episode,
      )).item!.servers.single;
      final target = original.addonDownload!;

      streams = [stream('renewed')];
      final refreshed = await playback.resolveDownload(target);
      expect(refreshed?.addonMedia?.url.queryParameters['ticket'], 'renewed');
      expect(
        refreshed?.addonDownload?.videoFingerprint,
        target.videoFingerprint,
      );
      expect(streamRequests, 2);
      // The fresh no-store response must also evict the previously cached URL.
      expect(
        (await playback.resolve(addon, movie, episode)).item!.servers.single.id,
        refreshed!.id,
      );
      expect(streamRequests, 3);

      streams = [stream('one'), stream('two')];
      expect(await playback.resolveDownload(target), isNull);
      streams = [stream('expired', hash: 'abcd1234abcd1235')];
      expect(await playback.resolveDownload(target), isNull);
      streams = [stream('renewed', allowed: false)];
      expect(await playback.resolveDownload(target), isNull);
    },
  );

  test(
    'configured paths, escaped custom IDs and standard extras use the SDK route',
    () async {
      Uri? requested;
      final AddonProtocol client = AddonProtocol(
        AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                requested = uri;
                return AddonPayload(
                  Uint8List.fromList(utf8.encode('{"metas":[]}')),
                );
              },
        ),
      );
      final Uri url = addonManifestUri(
        'stremio://test.example/private%2Fvalue/manifest.json?key=redacted',
      );
      expect(
        addonConfigureUri(url).toString(),
        'https://test.example/private%2Fvalue/configure?key=redacted',
      );
      await client.resource(
        manifest: url,
        type: 'movie',
        name: 'catalog',
        id: 'custom:scene/slash',
        extras: {'search': 'a&b / 50%', 'skip': '20'},
        allowLocal: false,
        cancellation: AddonCancellation(),
      );
      expect(
        requested.toString(),
        'https://test.example/private%2Fvalue/catalog/movie/custom%3Ascene%2Fslash/search=a%26b%20%2F%2050%25&skip=20.json?key=redacted',
      );
      final MiruShinDeepLink? parsed = MiruShinDeepLink.tryParse(
        url.replace(scheme: 'stremio').toString(),
      );
      expect(parsed, isA<MiruShinAddonDeepLink>());
      expect(parsed!.deduplicationKey, isNot(contains('redacted')));
      expect(
        () => addonManifestUri('https://me:secret@example.test/manifest.json'),
        throwsA(isA<AddonException>()),
      );
    },
  );

  test(
    'capability versions and per-resource ID prefix rules follow the manifest',
    () {
      final StremioManifest manifest = StremioManifest(_manifest);
      expect(manifest.supports('catalog', 'movie', 'all'), isTrue);
      expect(manifest.supports('stream', 'movie', 'mock:movie'), isTrue);
      expect(manifest.supports('stream', 'movie', 'other:movie'), isFalse);
      expect(manifest.supports('subtitles', 'movie', 'other:movie'), isTrue);
      expect(manifest.supports('subtitles', 'series', 'mock:movie'), isFalse);
      expect(MiruShinCapabilities(_capabilities).versions, {
        'reader': 1,
        'streamDetails': 1,
      });
      expect(
        () => StremioManifest({
          ..._manifest,
          'resources': [42],
        }),
        throwsA(isA<AddonException>()),
      );
    },
  );

  test('native HTTPS starts pinned connections with a TLS handshake', () async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(listener.close);
    final firstByte = Completer<int>();
    listener.listen((socket) {
      socket.listen((data) {
        if (!firstByte.isCompleted && data.isNotEmpty) {
          firstByte.complete(data.first);
        }
        socket.destroy();
      }, onError: (_) => socket.destroy());
    });
    final rejected = expectLater(
      HttpOverrides.runZoned(
        () => AddonProtocol(AddonTransport()).manifest(
          Uri.parse(
            'https://127.0.0.1:${listener.port}/configured/manifest.json',
          ),
          true,
          AddonCancellation(),
        ),
        createHttpClient: (context) =>
            _RealHttpOverrides().createHttpClient(context),
      ),
      throwsA(isA<AddonException>()),
    );
    // Record type 22 is a TLS handshake. No HTTP is sent before one succeeds.
    expect(await firstByte.future.timeout(const Duration(seconds: 4)), 22);
    await rejected;
  });

  test(
    'native transport requires local authorization and bounds HTTP responses',
    () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final Completer<void> entered = Completer<void>();
      server.listen((HttpRequest request) async {
        expect(request.headers.value('authorization'), isNull);
        switch (request.uri.path) {
          case '/manifest.json':
            request.response.write(jsonEncode(_manifest));
          case '/bad.json':
            request.response.write('{ not json');
          case '/huge.json':
            request.response.add(Uint8List(3 * 1024 * 1024));
          case '/redirect.json':
            request.response.statusCode = 307;
            request.response.headers.set(
              'Location',
              'http://localhost:${server.port}/manifest.json',
            );
          case '/slow.json':
            entered.complete();
            return;
          default:
            request.response.statusCode = 404;
        }
        await request.response.close();
      });
      final Uri base = Uri.http('127.0.0.1:${server.port}');
      await HttpOverrides.runZoned(
        () async {
          final AddonTransport transport = AddonTransport();
          final AddonCancellation cancel = AddonCancellation();
          Future<AddonJson> get(String path, {bool allow = true}) =>
              transport.json(
                base.resolve(path),
                allowLocal: allow,
                cancellation: cancel,
              );
          await expectLater(
            get('/manifest.json', allow: false),
            throwsA(isA<AddonException>()),
          );
          expect((await get('/manifest.json'))['id'], _manifest['id']);
          for (final String path in [
            '/bad.json',
            '/huge.json',
            '/redirect.json',
            '/missing.json',
          ]) {
            await expectLater(get(path), throwsA(isA<AddonException>()));
          }
          final Future<void> checked = expectLater(
            get('/slow.json'),
            throwsA(isA<AddonException>()),
          );
          await entered.future;
          cancel.cancel();
          await checked;
        },
        createHttpClient: (SecurityContext? context) =>
            _RealHttpOverrides().createHttpClient(context),
      );
    },
  );

  test(
    'failed addon is isolated and resolved durations stay with their source',
    () async {
      final NetworkAddon good = NetworkAddon(
        key: 'good',
        url: Uri.https('good.example', '/manifest.json'),
        rawManifest: _manifest,
        rawCapabilities: _capabilities,
        allowLocal: false,
      );
      final NetworkAddon failed = NetworkAddon(
        key: 'failed',
        url: Uri.https('failed.example', '/manifest.json'),
        rawManifest: _manifest,
        rawCapabilities: null,
        allowLocal: false,
      );
      final AddonProtocol protocol = AddonProtocol(
        AddonTransport(
          fetch:
              (
                uri, {
                required allowLocal,
                required cancellation,
                required maxBytes,
                required accept,
              }) async {
                if (uri.host == 'failed.example') {
                  throw const AddonException('Unavailable');
                }
                final AddonJson payload = uri.path.contains('stream-details')
                    ? {
                        'streams': [
                          {
                            'url': 'https://video.example/first.mp4',
                            'releaseId': 'a',
                            'segments': [
                              {
                                'type': 'opening',
                                'startMs': 1000,
                                'endMs': 4000,
                              },
                            ],
                          },
                          {
                            'url': 'https://video.example/second.m3u8',
                            'releaseId': 'b',
                            'segments': [
                              {
                                'type': 'opening',
                                'startMs': 5000,
                                'endMs': 9000,
                              },
                            ],
                          },
                        ],
                      }
                    : uri.path.contains('subtitles')
                    ? {'subtitles': []}
                    : {
                        'streams': [
                          {
                            'url': 'https://video.example/first.mp4',
                            'behaviorHints': {
                              'notWebReady': true,
                              'proxyHeaders': {
                                'request': {
                                  'Authorization': 'untrusted',
                                  'user-agent': 'test',
                                  'X-Injected': 'value',
                                },
                              },
                            },
                          },
                          {'url': 'https://video.example/second.m3u8'},
                          {'url': 'file:///restricted'},
                        ],
                      };
                return AddonPayload(
                  Uint8List.fromList(utf8.encode(jsonEncode(payload))),
                );
              },
        ),
      );
      final AddonMedia media = AddonMedia({
        'id': 'mock:one',
        'classification': 'general',
        'type': 'movie',
        'name': 'Mock video',
      }, expectedType: 'movie');
      final result = await AddonPlayback(
        protocol,
        [failed, good],
        AddonCancellation(),
      ).resolve(good, media, AddonEpisode.fromMedia(media).single);
      final servers = result.item!.servers;
      expect(servers, hasLength(2));
      expect(result.unsupported, 1);
      expect(servers.first.headers, {'user-agent': 'test'});
      expect(
        servers.first.timing!.segments.single.start,
        const Duration(seconds: 1),
      );
      expect(
        servers.last.timing!.segments.single.start,
        const Duration(seconds: 5),
      );
      expect(servers.first.id, isNot(servers.last.id));
    },
  );

  test(
    'segment resolver rejects out-of-bounds times and conflicting same-priority ranges',
    () {
      const SegmentResolver resolver = SegmentResolver();
      const VideoSegment corrected = VideoSegment(
        'opening',
        Duration(seconds: 5),
        Duration(seconds: 10),
      );
      expect(
        resolver.resolve(
          duration: const Duration(minutes: 2),
          sources: const [
            [corrected],
            [
              VideoSegment(
                'opening',
                Duration(seconds: 3),
                Duration(seconds: 6),
              ),
              VideoSegment(
                'recap',
                Duration(seconds: 8),
                Duration(seconds: 12),
              ),
              VideoSegment(
                'ending',
                Duration(seconds: 80),
                Duration(seconds: 100),
              ),
              VideoSegment(
                'ending',
                Duration(seconds: 81),
                Duration(seconds: 101),
              ),
              VideoSegment(
                'preview',
                Duration(seconds: 100),
                Duration(seconds: 121),
              ),
            ],
          ],
        ),
        [corrected],
      );
      expect(
        resolver.sameDuration(
          const Duration(seconds: 110),
          const Duration(seconds: 121),
        ),
        isFalse,
      );
    },
  );

  test('episode mapping never guesses across cours or specials', () {
    const episodes = [
      EpisodeMapping(
        videoId: 'one',
        cour: 1,
        season: 1,
        episode: 1,
        absolute: 1,
      ),
      EpisodeMapping(
        videoId: 'two',
        cour: 2,
        season: 1,
        episode: 1,
        absolute: 13,
      ),
      EpisodeMapping(videoId: 'three', kind: 'ova', season: 1, episode: 1),
    ];
    expect(
      EpisodeMapping.resolve(
        episodes,
        const EpisodeMapping(videoId: '', season: 1, episode: 1),
      ),
      isNull,
    );
    expect(
      EpisodeMapping.resolve(
        episodes,
        const EpisodeMapping(videoId: '', season: 1, episode: 1, cour: 2),
      ),
      'two',
    );
    expect(
      EpisodeMapping.resolve(
        episodes,
        const EpisodeMapping(videoId: '', kind: 'ova', season: 1, episode: 1),
      ),
      'three',
    );
    expect(
      MediaIdentity(
        {'anilist': '1', 'imdb': 'tt1'},
        scope: 'a',
        id: 'one',
      ).matches(
        MediaIdentity({'anilist': '1', 'imdb': 'tt2'}, scope: 'b', id: 'two'),
      ),
      isFalse,
    );
  });

  test(
    'upgrade leaves Legacy JS storage intact and gates execution for unacknowledged addon IDs',
    () async {
      const String oldConfig = '{"original":"kept"}';
      SharedPreferences.setMockInitialValues({
        LegacyJsNames.moduleSourcesKey: oldConfig,
      });
      final ProviderContainer container = ProviderContainer();
      addTearDown(container.dispose);
      expect(
        (await container.read(
          legacyAddonAccessProvider.future,
        )).allows('existing'),
        isFalse,
      );
      final LegacyAddonAccess access = container.read(
        legacyAddonAccessProvider.notifier,
      );
      await access.setEnabled(true, acknowledged: ['existing']);
      expect(
        container.read(legacyAddonAccessProvider).value!.allows('existing'),
        isTrue,
      );
      expect(
        container.read(legacyAddonAccessProvider).value!.allows('unreviewed'),
        isFalse,
      );
      await access.setEnabled(false);
      expect(
        container.read(legacyAddonAccessProvider).value!.allows('existing'),
        isFalse,
      );
      expect(
        (await SharedPreferences.getInstance()).getString(
          LegacyJsNames.moduleSourcesKey,
        ),
        oldConfig,
      );
    },
  );

  test(
    'registry persists configured URLs securely and serializes priority updates',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final ProviderContainer container = ProviderContainer();
      addTearDown(container.dispose);
      final UniversalAddons controller = container.read(
        universalAddonsProvider.notifier,
      );
      await container.read(universalAddonsProvider.future);
      NetworkAddon addon(String id) => NetworkAddon(
        key: id,
        url: Uri.https('addon.example', '/secret/config/manifest.json'),
        rawManifest: {..._manifest, 'id': id},
        rawCapabilities: null,
        allowLocal: false,
      );
      await Future.wait([
        controller.install(addon('A')),
        controller.install(addon('B')),
      ]);
      await controller.move('B', -1);
      await controller.setEnabled('A', false);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      final ProviderContainer restarted = ProviderContainer();
      addTearDown(restarted.dispose);
      final List<NetworkAddon> reloaded = await restarted.read(
        universalAddonsProvider.future,
      );
      expect(reloaded.map((entry) => entry.key), ['B', 'A']);
      expect(reloaded.last.enabled, isFalse);
    },
  );

  test(
    'manifest refresh retains an enabled-state change and rejects a replaced configuration',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final manifests = <Completer<AddonPayload>>[];
      final container = ProviderContainer(
        overrides: [
          addonProtocolProvider.overrideWithValue(
            AddonProtocol(
              AddonTransport(
                fetch:
                    (
                      uri, {
                      required allowLocal,
                      required cancellation,
                      required maxBytes,
                      required accept,
                    }) async {
                      if (uri.path.endsWith('/manifest.json')) {
                        final result = Completer<AddonPayload>();
                        manifests.add(result);
                        return result.future;
                      }
                      throw const AddonException(
                        'Fixture only supports the standard protocol.',
                        status: 404,
                      );
                    },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(universalAddonsProvider.notifier);
      await container.read(universalAddonsProvider.future);
      final url = Uri.https('addon.example', '/manifest.json', {
        'configuration': 'original',
      });
      AddonPayload manifest(String version) => AddonPayload(
        Uint8List.fromList(
          utf8.encode(jsonEncode({..._manifest, 'version': version})),
        ),
      );
      final initial = controller.inspect(
        url.toString(),
        allowLocal: false,
        cancellation: AddonCancellation(),
      );
      manifests[0].complete(manifest('1.0.0'));
      final addon = await initial;
      await controller.install(addon);

      final refresh = controller.refresh(addon, AddonCancellation());
      await controller.setEnabled(addon.key, false);
      manifests[1].complete(manifest('1.1.0'));
      await refresh;
      final disabled = (await container.read(
        universalAddonsProvider.future,
      )).single;
      expect(disabled.manifest.version, '1.1.0');
      expect(disabled.enabled, isFalse);

      final stale = controller.refresh(disabled, AddonCancellation());
      final checked = expectLater(stale, throwsA(isA<AddonException>()));
      final newUrl = url.replace(
        queryParameters: {'configuration': 'replacement'},
      );
      final next = controller.inspect(
        newUrl.toString(),
        allowLocal: false,
        cancellation: AddonCancellation(),
      );
      manifests[3].complete(manifest('2.0.0'));
      await controller.install(await next);
      manifests[2].complete(manifest('1.2.0'));
      await checked;
      final replaced = (await container.read(
        universalAddonsProvider.future,
      )).single;
      expect(replaced.url, newUrl);
      expect(replaced.manifest.version, '2.0.0');
      expect(replaced.enabled, isFalse);
    },
  );
}

class _RealHttpOverrides extends HttpOverrides {}
