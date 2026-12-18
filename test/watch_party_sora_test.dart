import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/sora_addons_provider.dart';
import 'package:mirushin/features/addons/application/sora_source_providers.dart';
import 'package:mirushin/features/addons/data/sora_addon_store.dart';
import 'package:mirushin/features/addons/data/sora_js_runtime.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch_party/application/watch_party_guest_resolver.dart';
import 'package:mirushin/features/watch_party/application/watch_party_source_descriptor.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

// IDs produced by the pre-IndexedDB JS build and current builds respectively.
const _legacy = 'video-3e435930';
const _current = 'video-1eec45d3';
const _url = 'https://modules.example.org/video/manifest.json';
const _host = SourceDescriptor(
  mediaId: 'anilist:1',
  mediaType: MediaType.anime,
  title: 'Video',
  originalTitle: '',
  posterUrl: '',
  backdropUrl: '',
  externalIds: {'sora_addon_id': _legacy, 'anilist': '1'},
  soraAddonId: _legacy,
  soraEpisodeHref: '/episode/1',
  seasonNumber: 1,
  episodeNumber: 1,
  serverId: 'server_0',
  qualityId: '720p',
);

SoraInstalledAddon _addon(
  String id, {
  String url = _url,
  bool enabled = true,
  String author = 'Example',
}) => SoraInstalledAddon.fromJson({
  'id': id,
  'enabled': enabled,
  'manifestUrl': url,
  'manifest': {
    'sourceName': 'Video',
    'author': author,
    'scriptUrl': 'video.js',
  },
});

class _Store extends SoraAddonStore {
  final registry = Completer<List<SoraInstalledAddon>>();
  @override
  Future<List<SoraInstalledAddon>> loadInstalled() => registry.future;
}

class _Runtime extends Fake implements SoraJsRuntime {}

class _Downloads extends DownloadController {
  @override
  List<DownloadedEpisode> build() => [];
  @override
  Future<void> ensureLoaded() async {}
}

class _Engine extends Fake implements PlayerEngine {
  @override
  final state = ValueNotifier(const PlayerEngineState(isInitialized: true));
}

NormalizedStreamBundle _guestBundle(SoraStreamRequest request) {
  const server = NormalizedServer(
    id: 'server_0',
    title: 'Guest',
    streamUrl: 'https://guest.example.org/1.mp4',
  );
  return NormalizedStreamBundle(
    addonId: request.addonId,
    episode: request.episode,
    selectedServer: server,
    availableServers: const [server],
  );
}

class _Playback extends PlaybackController {
  int loads = 0;
  final opening = Completer<void>();
  Completer<void>? openGate;
  Duration? lastSeek;
  @override
  PlaybackState build() => PlaybackState(item: _OldItem());
  @override
  Future<void> load(
    MediaPlaybackItem item, {
    PlaybackRouteHint? preferredPlaybackRoute,
  }) async {
    loads++;
    if (!opening.isCompleted) opening.complete();
    await openGate?.future;
    state = PlaybackState(
      item: item,
      server: item.servers.single,
      engine: _Engine(),
    );
  }

  @override
  Future<void> applyRemoteSeek(Duration position) async => lastSeek = position;
  @override
  Future<void> applyRemoteSpeed(double speed, {bool temporary = false}) async {}
  @override
  Future<void> applyRemotePlay() async {}
}

class _OldItem extends Fake implements MediaPlaybackItem {
  @override
  String get id => 'other';
  @override
  Map<String, String> get externalIds => const {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'matches the same manifest across old and new browser IDs in both directions',
    () {
      for (final (remote, local) in [
        (_legacy, _current),
        (_current, _legacy),
      ]) {
        final source = _host.withAddonId(remote);
        final mapped = watchPartyLocalSource(
          source,
          SoraAddonsState(installed: [_addon(local)]),
        );
        expect(mapped.soraAddonId, local);
        expect(mapped.externalIds['sora_addon_id'], local);
        expect(mapped.withAddonId(remote).toJson(), source.toJson());
        expect(source.soraAddonId, remote);
      }
    },
  );

  test(
    'clipboard imports account for the old hash in the local manifest URL too',
    () {
      expect(
        SoraAddonStore.matchesInstallationId(
          _addon(
            'video-6c3938c3',
            url: 'mirushin-local-addon://clipboard/e2451a2c',
          ),
          'video-7842db20',
        ),
        isTrue,
      );
      expect(
        SoraAddonStore.matchesInstallationId(
          _addon(
            'video-7842db20',
            url: 'mirushin-local-addon://clipboard/8f4ec118',
          ),
          'video-6c3938c3',
        ),
        isTrue,
      );
    },
  );

  test(
    'exact ID wins, ambiguous or unrelated installations never substitute',
    () {
      for (final installed in [
        [_addon(_legacy), _addon(_current)],
        [_addon(_current), _addon(_current)],
        [
          _addon(
            'video-91c985fe',
            url: 'https://modules.example.org/other/manifest.json',
          ),
        ],
        [_addon('video-12345678')],
        <SoraInstalledAddon>[],
      ]) {
        expect(
          watchPartyLocalSource(_host, SoraAddonsState(installed: installed)),
          same(_host),
        );
      }
    },
  );

  for (final directHost in [null, 'video.example.org']) {
    test(
      'a guest retries both Sora layers after 403 (offer: $directHost)',
      () async {
        SharedPreferences.setMockInitialValues({
          'legacyAddons.enabled.v1': true,
          'legacyAddons.acknowledgedIds.v1': [_current],
        });
        final store = _Store()..registry.complete([_addon(_current)]);
        var attempts = 0;
        final container = ProviderContainer.test(
          overrides: [
            soraAddonStoreProvider.overrideWithValue(store),
            soraJsRuntimeProvider.overrideWithValue(_Runtime()),
            downloadsProvider.overrideWith(_Downloads.new),
            playbackControllerProvider.overrideWith(_Playback.new),
            soraStreamResolveProvider.overrideWith((ref, request) async {
              expect(request.addonId, _current);
              if (++attempts == 1) {
                throw SoraAddonException(
                  'Denied (HTTP 403).',
                  directHost: directHost,
                );
              }
              return SoraResolvedStreams(
                addonId: request.addonId,
                episode: request.episode,
                candidates: const [
                  SoraStreamCandidate(
                    title: 'Server',
                    url: 'https://guest.example.org/1.mp4',
                  ),
                ],
                raw: const {},
              );
            }),
          ],
        );
        final resolver = container.read(Provider(WatchPartyGuestResolver.new));
        Future<bool> apply() => resolver.apply(
          _host,
          position: Duration.zero,
          speed: 1,
          temporarySpeedActive: false,
          playing: true,
        );
        try {
          await apply();
          fail('Expected the first attempt to report HTTP 403');
        } on WatchPartySourceUnavailable catch (error) {
          expect(error.message, 'Denied (HTTP 403).');
          expect(error.directPlayback?.host, kIsWeb ? directHost : null);
          if (kIsWeb && directHost != null) {
            expect(error.directPlayback!.addon.id, _current);
            final room = WatchPartyRoomState(
              status: WatchPartyConnectionStatus.connected,
              lastError: error.message,
              directPlayback: error.directPlayback,
            );
            expect(room.copyWith(clearError: true).directPlayback, isNull);
            expect(
              room.copyWith(lastError: 'another error').directPlayback,
              isNull,
            );
            expect(
              room
                  .copyWith(status: WatchPartyConnectionStatus.closed)
                  .directPlayback,
              isNull,
            );
          }
        }
        expect(attempts, 1);
        expect(await apply(), isTrue);
        expect(attempts, 2);
        expect(await apply(), isTrue);
        expect(attempts, 2);
      },
    );
  }

  test(
    'repeated host snapshots during startup open once and use the latest position',
    () async {
      SharedPreferences.setMockInitialValues({
        'legacyAddons.enabled.v1': true,
        'legacyAddons.acknowledgedIds.v1': [_current],
      });
      final store = _Store()..registry.complete([_addon(_current)]);
      final gate = Completer<void>();
      final player = _Playback()..openGate = gate;
      final container = ProviderContainer.test(
        overrides: [
          soraAddonStoreProvider.overrideWithValue(store),
          downloadsProvider.overrideWith(_Downloads.new),
          playbackControllerProvider.overrideWith(() => player),
          soraStreamBundleProvider.overrideWith(
            (ref, request) async => _guestBundle(request),
          ),
        ],
      );
      final resolver = container.read(Provider(WatchPartyGuestResolver.new));
      Future<bool> apply(int seconds, {bool force = false}) => resolver.apply(
        _host,
        position: Duration(seconds: seconds),
        speed: 1,
        temporarySpeedActive: false,
        playing: true,
        forceReload: force,
      );
      final first = apply(7);
      await player.opening.future;
      final second = apply(20);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      final results = await Future.wait([first, second]);
      expect(results.where((applied) => applied), hasLength(1));
      expect(player.loads, 1);
      expect(player.lastSeek, const Duration(seconds: 20));
      expect(await apply(30, force: true), isTrue);
      expect(player.loads, 2);
      expect(player.lastSeek, const Duration(seconds: 30));
    },
  );

  for (final mode in ['enabled', 'disabled', 'unapproved', 'missing']) {
    test(
      'cold guest waits for registry and honors local access ($mode)',
      () async {
        SharedPreferences.setMockInitialValues({
          'legacyAddons.enabled.v1': true,
          'legacyAddons.acknowledgedIds.v1': [
            mode == 'unapproved' ? _legacy : _current,
          ],
        });
        final store = _Store();
        final player = _Playback();
        final requests = <SoraStreamRequest>[];
        final container = ProviderContainer.test(
          overrides: [
            soraAddonStoreProvider.overrideWithValue(store),
            downloadsProvider.overrideWith(_Downloads.new),
            playbackControllerProvider.overrideWith(() => player),
            soraStreamBundleProvider.overrideWith((ref, request) async {
              requests.add(request);
              return _guestBundle(request);
            }),
          ],
        );
        final resolver = container.read(Provider(WatchPartyGuestResolver.new));
        Future<bool> apply() => resolver.apply(
          _host,
          position: const Duration(seconds: 7),
          speed: 1,
          temporarySpeedActive: false,
          playing: true,
        );
        final pending = apply();
        await Future<void>.delayed(Duration.zero);
        expect(requests, isEmpty);
        store.registry.complete([
          if (mode != 'missing') _addon(_current, enabled: mode != 'disabled'),
        ]);
        if (mode != 'enabled') {
          await expectLater(
            pending,
            throwsA(
              isA<WatchPartySourceUnavailable>().having(
                (error) => error.message,
                'reason',
                mode == 'missing'
                    ? watchPartyMissingAddonError
                    : watchPartyDisabledAddonError,
              ),
            ),
          );
          expect(requests, isEmpty);
          return;
        }
        expect(await pending, isTrue);
        expect(await apply(), isTrue);
        expect(requests.single.addonId, _current);
        expect(requests.single.episode.href, _host.soraEpisodeHref);
        expect(player.loads, 1);
        final playback = container.read(playbackControllerProvider);
        final item = playback.item!;
        expect(item.externalIds['sora_addon_id'], _current);
        expect(item.startPolicy, PlaybackStartPolicy.explicitPosition);
        expect(item.ignoreProgress, isFalse);
        expect(item.startPosition, const Duration(seconds: 7));
        expect(item.initialQualityId, '720p');
        // Now share from this install. Another user imported the same manifest
        // from a file instead of the catalog, with their own Worker.
        final source = watchPartySourceDescriptorFor(
          playback,
          addons: container.read(soraAddonsProvider),
        )!;
        final wire = WatchPartyEvent(
          type: WatchPartyEventType.stateSnapshot,
          source: source,
        ).toJson();
        expect(wire.toString(), isNot(contains(_url)));
        expect(wire.toString(), isNot(contains('guest.example.org')));
        expect(wire.toString(), isNot(contains('video.js')));
        final received = WatchPartyEvent.fromJson(wire).source!;
        expect(received.soraAddonFingerprint, hasLength(64));
        final file = _addon(
          'video-6c3938c3',
          url: 'mirushin-local-addon://clipboard/e2451a2c',
        );
        final other = _addon('another', author: 'Someone else');
        SourceDescriptor resolve(List<SoraInstalledAddon> installed) =>
            watchPartyLocalSource(
              received,
              SoraAddonsState(installed: installed),
            );
        expect(resolve([file, other]).soraAddonId, file.id);
        expect(resolve([other]), same(received));
        expect(resolve([file, _addon(_legacy)]), same(received));
        expect(resolve([file, _addon(_current)]), same(received));
      },
    );
  }
}
