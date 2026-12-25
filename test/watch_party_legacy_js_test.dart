import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/application/legacy_js_addons_provider.dart';
import 'package:mirushin/features/addons/application/legacy_js_source_providers.dart';
import 'package:mirushin/features/addons/data/legacy_js_addon_store.dart';
import 'package:mirushin/features/addons/data/legacy_js_runtime.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/downloads/application/downloads_provider.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/watch/domain/normalized_models.dart';
import 'package:mirushin/features/watch/domain/stream_identity.dart';
import 'package:mirushin/features/watch_party/application/party_stream_preferences.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/application/watch_party_guest_resolver.dart';
import 'package:mirushin/features/watch_party/application/watch_party_source_descriptor.dart';
import 'package:mirushin/features/watch_party/data/watch_party_transport.dart';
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
  externalIds: {LegacyJsNames.addonId: _legacy, 'anilist': '1'},
  legacyJsAddonId: _legacy,
  legacyJsEpisodeHref: '/episode/1',
  seasonNumber: 1,
  episodeNumber: 1,
  serverId: 'server_0',
  qualityId: '720p',
);

LegacyJsInstalledAddon _addon(
  String id, {
  String url = _url,
  bool enabled = true,
  String author = 'Example',
}) => LegacyJsInstalledAddon.fromJson({
  'id': id,
  'enabled': enabled,
  'manifestUrl': url,
  'manifest': {
    'sourceName': 'Video',
    'author': author,
    'scriptUrl': 'video.js',
  },
});

class _Store extends LegacyJsAddonStore {
  final registry = Completer<List<LegacyJsInstalledAddon>>();
  @override
  Future<List<LegacyJsInstalledAddon>> loadInstalled() => registry.future;
}

class _Runtime extends Fake implements LegacyJsRuntime {}

class _Downloads extends DownloadController {
  @override
  List<DownloadedEpisode> build() => [];
  @override
  Future<void> ensureLoaded() async {}
}

class _Engine extends Fake implements PlayerEngine, PausedBufferProbe {
  _Engine({this.supportsSeamlessRateChanges = true});

  @override
  final bool supportsSeamlessRateChanges;

  final rates = <double>[];
  @override
  Future<void> setPlaybackSpeed(double speed) async {
    rates.add(speed);
    state.value = state.value.copyWith(playbackSpeed: speed);
  }

  int probes = 0;
  @override
  PausedMediaReadiness? pausedReadiness;

  @override
  Future<void> refreshBufferedRanges() async {
    probes++;
    state.value = state.value.copyWith(
      buffered: const [
        PlayerBufferedRange(start: Duration.zero, end: Duration(seconds: 60)),
      ],
    );
  }

  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(isInitialized: true),
  );
}

NormalizedStreamBundle _guestBundle(LegacyJsStreamRequest request) {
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
  _Playback({this.engine});
  final _Engine? engine;
  int loads = 0;
  final opening = Completer<void>();
  Completer<void>? openGate;
  Duration? lastSeek;
  @override
  PlaybackState build() => PlaybackState(
    item: _OldItem(),
    engine: engine,
    desiredPlaying: engine?.state.value.isPlaying ?? false,
  );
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
      server: item.servers.first,
      engine: _Engine(),
    );
  }

  @override
  Future<void> applyRemoteSeek(Duration position) async => lastSeek = position;
  @override
  Future<void> applyRemoteSpeed(double speed, {bool temporary = false}) async {}
  @override
  Future<void> applyRemotePlay() async {
    state = state.copyWith(desiredPlaying: true);
  }

  @override
  Future<void> applyRemotePause() async {
    state = state.copyWith(desiredPlaying: false);
  }
}

class _OldItem extends Fake implements MediaPlaybackItem {
  @override
  String get id => 'other';
  @override
  Map<String, String> get externalIds => const {};
}

class _Transport implements WatchPartyTransport {
  final incoming = StreamController<WatchPartyIncomingMessage>.broadcast(
    sync: true,
  );
  final members = StreamController<List<WatchPartyParticipant>>.broadcast(
    sync: true,
  );
  final sent = <WatchPartyEvent>[];
  @override
  Stream<WatchPartyIncomingMessage> get messages => incoming.stream;
  @override
  Stream<WatchPartyTransportUpdate> get updates => const Stream.empty();
  @override
  Stream<List<WatchPartyParticipant>> get participants => members.stream;
  @override
  bool get isConnected => true;
  @override
  Future<void> send(
    WatchPartyEvent event, {
    String? targetParticipantId,
  }) async => sent.add(event);
  @override
  Future<void> disconnect({bool closeRoom = false}) async {
    await incoming.close();
    await members.close();
  }

  @override
  Future<void> resume() async {}
  void receive(WatchPartyEvent event, [String? id]) => incoming.add(
    WatchPartyIncomingMessage(
      WatchPartyEvent.fromJson(event.toJson()),
      senderParticipantId: id,
    ),
  );
}

class _DelayedEngine extends _Engine {
  final pending = Completer<void>();
  Duration? requested;
  @override
  Future<void> seekTo(Duration target) async {
    requested = target;
    await pending.future;
    state.value = state.value.copyWith(position: target);
  }
}

class _RealSeek extends PlaybackController {
  _RealSeek(this.engine);
  final _Engine engine;
  @override
  PlaybackState build() => PlaybackState(engine: engine, desiredPlaying: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a late registry read cannot update a disposed guest', () async {
    final store = _Store();
    final container = ProviderContainer(
      overrides: [legacyJsAddonStoreProvider.overrideWithValue(store)],
    );
    final loading = container
        .read(legacyJsAddonsProvider.notifier)
        .ensureLoaded();
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    store.registry.complete([]);
    await loading;
  });

  test(
    'authorized guest seek via host: compare broadcast with requested position while engine seeking',
    () => fakeAsync((time) {
      SharedPreferences.setMockInitialValues({});
      final e = _DelayedEngine();
      const old = Duration(milliseconds: 627250),
          requested = Duration(milliseconds: 1327425);
      e.state.value = const PlayerEngineState(
        isInitialized: true,
        isPlaying: true,
        position: old,
        duration: Duration(minutes: 25),
      );
      final controller = _RealSeek(e);
      final c = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(() => controller),
          watchPartyProvider.overrideWith(
            () => WatchPartyController(stopwatch: clock.stopwatch()),
          ),
        ],
      );
      final hc = c.read(watchPartyProvider.notifier), t = _Transport();
      hc.debugConnect(t, WatchPartyRole.host);
      hc.setGuestSeekAllowed(true);
      t.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.seek,
          position: requested,
          isPlaying: true,
          sentAt: DateTime.now().millisecondsSinceEpoch + 60000,
        ),
        "guest-1",
      );
      time.flushMicrotasks();
      final sent = t.sent
          .where((m) => m.type == WatchPartyEventType.seek)
          .toList();
      expect(e.requested, requested);
      expect(sent, isEmpty);
      e.pending.complete();
      time.flushMicrotasks();
      expect(
        t.sent.singleWhere((e) => e.type == WatchPartyEventType.seek).position,
        requested,
      );
      unawaited(hc.leave());
      time.flushMicrotasks();
    }),
  );
  test(
    "duplicate seeks never move the playhead twice",
    () => fakeAsync((time) {
      SharedPreferences.setMockInitialValues({});
      final e = _Engine(supportsSeamlessRateChanges: false);
      e.state.value = const PlayerEngineState(
        isInitialized: true,
        isPlaying: true,
        position: Duration(minutes: 11),
      );
      final p = _Playback(engine: e);
      final c = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(() => p),
          watchPartyProvider.overrideWith(
            () => WatchPartyController(stopwatch: clock.stopwatch()),
          ),
        ],
      );
      final g = c.read(watchPartyProvider.notifier), t = _Transport();
      g.debugConnect(t, WatchPartyRole.guest);
      final event = WatchPartyEvent(
        type: WatchPartyEventType.seek,
        position: const Duration(milliseconds: 1327425),
        isPlaying: true,
        sentAt: DateTime.now().millisecondsSinceEpoch + 60000,
      );
      t.receive(event);
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 1));
      expect(p.lastSeek, event.position);
      p.lastSeek = null;
      e.state.value = e.state.value.copyWith(
        position: const Duration(milliseconds: 1328425),
      );
      t.receive(event);
      time.flushMicrotasks();
      expect(p.lastSeek, isNull);
      unawaited(g.leave());
      time.flushMicrotasks();
    }),
  );
  test(
    'paused relay guest reports recovery once and waits for host resume',
    () => fakeAsync((time) {
      SharedPreferences.setMockInitialValues({
        'legacyAddons.enabled.v1': true,
        'legacyAddons.acknowledgedIds.v1': [_current],
      });
      final store = _Store()..registry.complete([_addon(_current)]);
      final player = _Playback();
      final container = ProviderContainer.test(
        overrides: [
          legacyJsAddonStoreProvider.overrideWithValue(store),
          downloadsProvider.overrideWith(_Downloads.new),
          playbackControllerProvider.overrideWith(() => player),
          watchPartyProvider.overrideWith(
            () => WatchPartyController(stopwatch: clock.stopwatch()),
          ),
          legacyJsStreamBundleProvider.overrideWith(
            (ref, request) async => _guestBundle(request),
          ),
        ],
      );
      final room = container.read(watchPartyProvider.notifier);
      final line = _Transport();
      room.debugConnect(line, WatchPartyRole.guest);
      line.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.stateSnapshot,
          source: _host,
          sourceRevision: 1,
          isPlaying: true,
        ),
      );
      time.elapse(const Duration(milliseconds: 500));
      final engine =
          container.read(playbackControllerProvider).engine! as _Engine;
      engine.state.value = engine.state.value.copyWith(isBuffering: true);
      engine.pausedReadiness = PausedMediaReadiness.waiting;
      time.elapse(const Duration(seconds: 2));
      expect(line.sent.last.buffering, isTrue);
      void hostWait(bool waiting) => line.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.positionSync,
          waiting: waiting,
          isPlaying: !waiting,
          sourceRevision: 1,
        ),
      );
      hostWait(true);
      time.elapse(const Duration(seconds: 1));
      expect(line.sent.last.buffering, isTrue);
      final count = line.sent.length;
      engine.pausedReadiness = PausedMediaReadiness.canPlay;
      time.elapse(const Duration(seconds: 1));
      expect(line.sent, hasLength(count + 1));
      expect(line.sent.last.buffering, isFalse);
      expect(line.sent.last.sourceRevision, 1);
      expect(
        container.read(playbackControllerProvider).desiredPlaying,
        isFalse,
      );
      hostWait(false);
      time.flushMicrotasks();
      expect(container.read(playbackControllerProvider).desiredPlaying, isTrue);
      unawaited(room.leave());
      time.flushMicrotasks();
    }),
  );

  test(
    'two guests block playback until ready, disconnected, or bypassed',
    () async {
      SharedPreferences.setMockInitialValues({});
      final player = _Playback();
      final container = ProviderContainer.test(
        overrides: [playbackControllerProvider.overrideWith(() => player)],
      );
      final room = container.read(watchPartyProvider.notifier);
      final line = _Transport();
      room.debugConnect(line, WatchPartyRole.host);
      await player.applyRemotePlay();
      void report(String id, bool stalled, [int revision = 0]) => line.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.helloRequest,
          buffering: stalled,
          sourceRevision: revision,
        ),
        id,
      );
      report('first', true, 99);
      expect(container.read(watchPartyProvider).waiting, isFalse);
      report('first', true);
      report('second', true);
      expect(
        container.read(playbackControllerProvider).desiredPlaying,
        isFalse,
      );
      report('first', false);
      expect(line.sent.last.waiting, isTrue);
      line.members.add([]);
      expect(line.sent.last.waiting, isFalse);
      expect(container.read(playbackControllerProvider).desiredPlaying, isTrue);
      report('first', true);
      room.continueWithoutWaiting();
      report('first', true);
      expect(container.read(watchPartyProvider).waiting, isFalse);
      report('first', false);
      await player.applyRemotePause();
      report('first', true);
      report('first', false);
      expect(
        container.read(playbackControllerProvider).desiredPlaying,
        isFalse,
      );
      await room.leave();
    },
  );

  for (final mode in WatchPartyConnectionMode.values) {
    test('$mode a stall aligns guests while paused, once per wait', () async {
      SharedPreferences.setMockInitialValues({});
      final engine = _Engine();
      engine.state.value = engine.state.value.copyWith(
        position: const Duration(seconds: 32),
        isPlaying: true,
      );
      final player = _Playback(engine: engine);
      final container = ProviderContainer.test(
        overrides: [playbackControllerProvider.overrideWith(() => player)],
      );
      final room = container.read(watchPartyProvider.notifier);
      final line = _Transport();
      room.debugConnect(line, WatchPartyRole.guest, mode: mode);
      void report(int index, bool waiting) => line.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.positionSync,
          epoch: 'host-session-test',
          sequence: index,
          position: const Duration(seconds: 28),
          waiting: waiting,
          isPlaying: !waiting,
          advancing: false,
        ),
      );
      report(1, true);
      await Future<void>.delayed(Duration.zero);
      expect(player.lastSeek, const Duration(seconds: 28));
      expect(container.read(watchPartyProvider).waiting, isTrue);
      player.lastSeek = null;
      report(2, true);
      await Future<void>.delayed(Duration.zero);
      expect(player.lastSeek, isNull);
      engine.state.value = engine.state.value.copyWith(
        isPlaying: false,
        position: const Duration(seconds: 28),
      );
      report(3, false);
      await Future<void>.delayed(Duration.zero);
      expect(player.lastSeek, isNull);
      expect(container.read(playbackControllerProvider).desiredPlaying, isTrue);
      await room.leave();
    });

    test(
      '$mode manual release realigns a frozen guest before resuming at 2x',
      () => fakeAsync((time) {
        SharedPreferences.setMockInitialValues({});
        final engine = _Engine();
        engine.state.value = engine.state.value.copyWith(
          position: const Duration(seconds: 26),
          isPlaying: true,
          playbackSpeed: 2,
        );
        final player = _Playback(engine: engine);
        final container = ProviderContainer.test(
          overrides: [
            playbackControllerProvider.overrideWith(() => player),
            watchPartyProvider.overrideWith(
              () => WatchPartyController(stopwatch: clock.stopwatch()),
            ),
          ],
        );
        final room = container.read(watchPartyProvider.notifier);
        final line = _Transport();
        room.debugConnect(line, WatchPartyRole.guest, mode: mode);
        time.elapse(const Duration(seconds: 4));
        void update(bool waiting) => line.receive(
          WatchPartyEvent(
            type: WatchPartyEventType.positionSync,
            position: const Duration(seconds: 33),
            speed: 2,
            waiting: waiting,
            isPlaying: !waiting,
            advancing: false,
          ),
        );
        update(true);
        time.flushMicrotasks();
        expect(player.lastSeek, isNull);
        engine.state.value = engine.state.value.copyWith(isPlaying: false);
        time.elapse(const Duration(seconds: 2));
        update(false);
        time.flushMicrotasks();
        expect(player.lastSeek, const Duration(seconds: 33));
        expect(
          container.read(playbackControllerProvider).desiredPlaying,
          isTrue,
        );
        unawaited(room.leave());
        time.flushMicrotasks();
      }),
    );

    for (final speed in [1.0, 2.0]) {
      test(
        '$mode frozen timestamps never rewind a moving guest at ${speed}x',
        () => fakeAsync((time) {
          SharedPreferences.setMockInitialValues({});
          final engine = _Engine(supportsSeamlessRateChanges: false);
          final player = _Playback(engine: engine);
          final container = ProviderContainer.test(
            overrides: [
              playbackControllerProvider.overrideWith(() => player),
              watchPartyProvider.overrideWith(
                () => WatchPartyController(stopwatch: clock.stopwatch()),
              ),
            ],
          );
          final room = container.read(watchPartyProvider.notifier);
          final line = _Transport();
          room.debugConnect(line, WatchPartyRole.guest, mode: mode);
          const start = Duration(milliseconds: 627250);
          final origin = DateTime.now().millisecondsSinceEpoch + 60000;
          try {
            for (var ms = 0; ms <= 60000; ms += 250) {
              engine.state.value = engine.state.value.copyWith(
                position: start + Duration(milliseconds: ms) * speed,
                isPlaying: true,
                playbackSpeed: speed,
              );
              if (ms % 10000 == 0) {
                line.receive(
                  WatchPartyEvent(
                    type: WatchPartyEventType.positionSync,
                    sentAt: origin + ms,
                    position: start,
                    speed: speed,
                    isPlaying: true,
                  ),
                );
              }
              time.elapse(const Duration(milliseconds: 250));
            }
            expect(player.lastSeek, isNull);
            expect(
              line.sent.where(
                (m) => m.type == WatchPartyEventType.helloRequest,
              ),
              hasLength(1),
            );
          } finally {
            unawaited(room.leave());
            time.flushMicrotasks();
          }
        }),
      );
    }

    test(
      '$mode WebKit guest keeps a steady rate between host commands',
      () => fakeAsync((time) {
        SharedPreferences.setMockInitialValues({});
        final engine = _Engine(supportsSeamlessRateChanges: false);
        final player = _Playback(engine: engine);
        final container = ProviderContainer.test(
          overrides: [
            playbackControllerProvider.overrideWith(() => player),
            watchPartyProvider.overrideWith(
              () => WatchPartyController(stopwatch: clock.stopwatch()),
            ),
          ],
        );
        final room = container.read(watchPartyProvider.notifier);
        final line = _Transport();
        room.debugConnect(line, WatchPartyRole.guest, mode: mode);
        final interval = mode == WatchPartyConnectionMode.selfHostedRelay
            ? 10000
            : 1000;
        var ms = 0;
        // A clock ahead of the guest keeps wall-clock transit out of this test.
        final origin = DateTime.now().millisecondsSinceEpoch + 60000;
        void heartbeat(int driftMs) {
          line.receive(
            WatchPartyEvent(
              type: WatchPartyEventType.positionSync,
              sentAt: origin + ms,
              position: Duration(milliseconds: 30000 + ms + driftMs),
              isPlaying: true,
            ),
          );
          for (var i = 0; i < interval; i += 250) {
            ms += 250;
            engine.state.value = engine.state.value.copyWith(
              position: Duration(milliseconds: 30000 + ms),
              isPlaying: true,
            );
            time.elapse(const Duration(milliseconds: 250));
          }
        }

        try {
          // Reproduce repeated crossings of the old one-second rate threshold.
          while (ms < 210000) {
            heartbeat(ms ~/ interval % 2 == 0 ? 1100 : 900);
          }
          expect(engine.rates, isEmpty);
          expect(player.lastSeek, isNull);
          heartbeat(4200);
          expect(player.lastSeek, isNull, reason: 'one late host update');
          heartbeat(0);
          heartbeat(2200);
          expect(player.lastSeek, isNull);
          final expected = Duration(milliseconds: 30000 + ms + 2200 + 250);
          heartbeat(2200);
          expect(player.lastSeek, expected);
          expect(engine.rates, isEmpty);

          // An explicit seek is immediate, even during automatic seek cooldown.
          line.receive(
            WatchPartyEvent(
              type: WatchPartyEventType.seek,
              position: const Duration(seconds: 12),
              isPlaying: false,
            ),
          );
          expect(player.lastSeek, const Duration(seconds: 12));
          time.flushMicrotasks();
          expect(
            container.read(playbackControllerProvider).desiredPlaying,
            isFalse,
          );
          expect(
            line.sent.where((e) => e.type == WatchPartyEventType.seek),
            isEmpty,
          );
        } finally {
          unawaited(room.leave());
          time.flushMicrotasks();
        }
      }),
    );

    test(
      '$mode keeps personal audio across snapshots, retry and episodes',
      () async {
        SharedPreferences.setMockInitialValues({
          'legacyAddons.enabled.v1': true,
          'legacyAddons.acknowledgedIds.v1': [_current],
        });
        final store = _Store()..registry.complete([_addon(_current)]);
        final player = _Playback();
        var names = ['SubVost', 'SHIZA Project', 'AniLibria'];
        var requests = 0;
        Completer<void>? delayedResponse;
        final container = ProviderContainer.test(
          overrides: [
            legacyJsAddonStoreProvider.overrideWithValue(store),
            downloadsProvider.overrideWith(_Downloads.new),
            playbackControllerProvider.overrideWith(() => player),
            legacyJsStreamBundleProvider.overrideWith((ref, request) async {
              requests++;
              if (delayedResponse != null) await delayedResponse.future;
              final servers = [
                for (final (index, name) in names.indexed)
                  NormalizedServer(
                    id: 'server_$index',
                    title: '$name (CVH)',
                    streamUrl: 'https://local.example.org/$index.mp4',
                  ),
              ];
              return NormalizedStreamBundle(
                addonId: request.addonId,
                episode: request.episode,
                selectedServer: servers.first,
                availableServers: servers,
              );
            }),
          ],
        );
        final controller = container.read(watchPartyProvider.notifier);
        final line = _Transport();
        controller.debugConnect(line, WatchPartyRole.guest, mode: mode);
        WatchPartyRoomState room() => container.read(watchPartyProvider);
        String? playing() =>
            container.read(playbackControllerProvider).server?.name;
        Future<void> flush() async {
          for (var i = 0; i < 12; i++) {
            await Future<void>.delayed(Duration.zero);
          }
        }

        Future<void> host(String title, int revision, {int episode = 1}) async {
          final source = SourceDescriptor.fromJson({
            ..._host.toJson(),
            'streamKey': streamIdentity('$title (CVH)', null),
            'episodeNumber': episode,
            LegacyJsNames.partyEpisodeHref: '/episode/$episode',
          });
          line.receive(
            WatchPartyEvent(
              type: WatchPartyEventType.stateSnapshot,
              source: source,
              sourceRevision: revision,
              waiting: false,
              isPlaying: true,
            ),
          );
          await flush();
        }

        await host('SHIZA Project', 1);
        expect(playing(), 'SHIZA Project (CVH)');
        expect(room().streams, hasLength(3));
        await controller.selectStream(room().streams.first);
        expect(playing(), 'SubVost (CVH)');
        expect(
          line.sent.where(
            (e) => e.type == WatchPartyEventType.streamChangeRequested,
          ),
          isEmpty,
        );
        await host('AniLibria', 2);
        expect(playing(), 'SubVost (CVH)');
        final before = requests;
        names = names.reversed.toList();
        final relay = mode == WatchPartyConnectionMode.selfHostedRelay;
        if (relay) delayedResponse = Completer<void>();
        controller.retryHostSource();
        if (relay) {
          Future<void> until(bool Function() condition) async {
            for (var i = 0; i < 100 && !condition(); i++) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            expect(condition(), isTrue);
          }

          await until(() => line.sent.last.buffering == true);
          line.receive(
            WatchPartyEvent(
              type: WatchPartyEventType.positionSync,
              waiting: true,
              sourceRevision: 2,
              position: const Duration(seconds: 5),
            ),
          );
          // The old player must also stop while the extractor is pending.
          await until(
            () => !container.read(playbackControllerProvider).desiredPlaying,
          );
          delayedResponse!.complete();
          await until(() => line.sent.last.buffering == false);
          final paused = container.read(playbackControllerProvider);
          expect(paused.desiredPlaying, isFalse);
          expect((paused.engine! as _Engine).probes, greaterThan(0));
          expect(paused.item!.startPosition, const Duration(seconds: 5));
          line.receive(
            WatchPartyEvent(
              type: WatchPartyEventType.positionSync,
              waiting: false,
              isPlaying: true,
              sourceRevision: 2,
              position: const Duration(seconds: 5),
            ),
          );
          await until(
            () => container.read(playbackControllerProvider).desiredPlaying,
          );
          delayedResponse = null;
        }
        await flush();
        expect(requests, before + 1);
        expect(playing(), 'SubVost (CVH)');
        await host('AniLibria', 3, episode: 2);
        expect(playing(), 'SubVost (CVH)');
        final prefs = PartyStreamPreferences();
        expect(
          (await prefs.read(prefs.scope(_host)))?.key,
          room().personalStreamKey,
        );
        await controller.selectStream(null);
        expect(playing(), 'AniLibria (CVH)');
        expect(await prefs.read(prefs.scope(_host)), isNull);
        await host('SHIZA Project', 1);
        expect(playing(), 'AniLibria (CVH)');
        await host('Missing', 4, episode: 3);
        expect(room().lastError, watchPartySourceUnavailableError);
        expect(room().streams, isNotEmpty);
        await controller.selectStream(room().streams.last);
        expect(room().lastError, isNull);
        expect(playing(), 'SubVost (CVH)');
        await controller.selectStream(room().streams.first, everyone: true);
        expect(
          line.sent.where(
            (e) => e.type == WatchPartyEventType.streamChangeRequested,
          ),
          isEmpty,
        );
        line.receive(
          WatchPartyEvent(
            type: WatchPartyEventType.permissionsChanged,
            permissions: const WatchPartyPermissions(canChangeStream: true),
          ),
        );
        await controller.selectStream(room().streams.first, everyone: true);
        final request = line.sent.last;
        expect(request.type, WatchPartyEventType.streamChangeRequested);
        expect(
          request.source?.streamKey,
          streamIdentity('AniLibria (CVH)', null),
        );
        expect(request.source?.legacyJsAddonId, _legacy);
        expect(playing(), 'SubVost (CVH)');
        await host('AniLibria', 5, episode: 3);
        expect(playing(), 'AniLibria (CVH)');
        expect(room().personalStreamKey, isNull);
        await controller.leave();
      },
    );
  }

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
          LegacyJsAddonsState(installed: [_addon(local)]),
        );
        expect(mapped.legacyJsAddonId, local);
        expect(mapped.externalIds[LegacyJsNames.addonId], local);
        expect(mapped.withAddonId(remote).toJson(), source.toJson());
        expect(source.legacyJsAddonId, remote);
      }
    },
  );

  test(
    'clipboard imports account for the old hash in the local manifest URL too',
    () {
      expect(
        LegacyJsAddonStore.matchesInstallationId(
          _addon(
            'video-6c3938c3',
            url: 'mirushin-local-addon://clipboard/e2451a2c',
          ),
          'video-7842db20',
        ),
        isTrue,
      );
      expect(
        LegacyJsAddonStore.matchesInstallationId(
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
        <LegacyJsInstalledAddon>[],
      ]) {
        expect(
          watchPartyLocalSource(
            _host,
            LegacyJsAddonsState(installed: installed),
          ),
          same(_host),
        );
      }
    },
  );

  for (final directHost in [null, 'video.example.org']) {
    test(
      'a guest retries both Legacy JS layers after 403 (offer: $directHost)',
      () async {
        SharedPreferences.setMockInitialValues({
          'legacyAddons.enabled.v1': true,
          'legacyAddons.acknowledgedIds.v1': [_current],
        });
        final store = _Store()..registry.complete([_addon(_current)]);
        var attempts = 0;
        final container = ProviderContainer.test(
          overrides: [
            legacyJsAddonStoreProvider.overrideWithValue(store),
            legacyJsRuntimeProvider.overrideWithValue(_Runtime()),
            downloadsProvider.overrideWith(_Downloads.new),
            playbackControllerProvider.overrideWith(_Playback.new),
            legacyJsStreamResolveProvider.overrideWith((ref, request) async {
              expect(request.addonId, _current);
              if (++attempts == 1) {
                throw LegacyJsAddonException(
                  'Denied (HTTP 403).',
                  directHost: directHost,
                );
              }
              return LegacyJsResolvedStreams(
                addonId: request.addonId,
                episode: request.episode,
                candidates: const [
                  LegacyJsStreamCandidate(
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
          legacyJsAddonStoreProvider.overrideWithValue(store),
          downloadsProvider.overrideWith(_Downloads.new),
          playbackControllerProvider.overrideWith(() => player),
          legacyJsStreamBundleProvider.overrideWith(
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
        final requests = <LegacyJsStreamRequest>[];
        final container = ProviderContainer.test(
          overrides: [
            legacyJsAddonStoreProvider.overrideWithValue(store),
            downloadsProvider.overrideWith(_Downloads.new),
            playbackControllerProvider.overrideWith(() => player),
            legacyJsStreamBundleProvider.overrideWith((ref, request) async {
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
        expect(requests.single.episode.href, _host.legacyJsEpisodeHref);
        expect(player.loads, 1);
        final playback = container.read(playbackControllerProvider);
        final item = playback.item!;
        expect(item.externalIds[LegacyJsNames.addonId], _current);
        expect(item.startPolicy, PlaybackStartPolicy.explicitPosition);
        expect(item.ignoreProgress, isFalse);
        expect(item.startPosition, const Duration(seconds: 7));
        expect(item.initialQualityId, '720p');
        // Now share from this install. Another user imported the same manifest
        // from a file instead of the catalog, with their own Worker.
        final source = watchPartySourceDescriptorFor(
          playback,
          addons: container.read(legacyJsAddonsProvider),
        )!;
        final wire = WatchPartyEvent(
          type: WatchPartyEventType.stateSnapshot,
          source: source,
        ).toJson();
        expect(wire.toString(), isNot(contains(_url)));
        expect(wire.toString(), isNot(contains('guest.example.org')));
        expect(wire.toString(), isNot(contains('video.js')));
        final received = WatchPartyEvent.fromJson(wire).source!;
        expect(received.legacyJsAddonFingerprint, hasLength(64));
        final file = _addon(
          'video-6c3938c3',
          url: 'mirushin-local-addon://clipboard/e2451a2c',
        );
        final other = _addon('another', author: 'Someone else');
        SourceDescriptor resolve(List<LegacyJsInstalledAddon> installed) =>
            watchPartyLocalSource(
              received,
              LegacyJsAddonsState(installed: installed),
            );
        expect(resolve([file, other]).legacyJsAddonId, file.id);
        expect(resolve([other]), same(received));
        expect(resolve([file, _addon(_legacy)]), same(received));
        expect(resolve([file, _addon(_current)]), same(received));
      },
    );
  }
}
