import 'dart:async';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/data/watch_party_transport.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Each peer runs its own real playback queue, room controller and timers.
// Only the decoder and the ordered network links are simulated.
class _Decoder extends Fake implements PlayerEngine {
  @override
  final ValueNotifier<PlayerEngineState> state = ValueNotifier(
    const PlayerEngineState(
      isInitialized: true,
      isPlaying: true,
      duration: Duration(minutes: 20),
    ),
  );
  final seeks = <Duration>[];
  final commands = <bool>[];
  Completer<void>? pauseGate;
  Completer<void>? playGate;
  Completer<void>? seekGate;
  bool latePause = false;

  void report(bool playing) =>
      state.value = state.value.copyWith(isPlaying: playing);

  @override
  Future<void> play() async {
    commands.add(true);
    await playGate?.future;
    report(true);
  }

  @override
  Future<void> pause() async {
    commands.add(false);
    await pauseGate?.future;
    if (!latePause) report(false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    await seekGate?.future;
    state.value = state.value.copyWith(position: position);
  }
}

class _Player extends PlaybackController {
  final decoder = _Decoder();
  @override
  PlaybackState build() => PlaybackState(engine: decoder, desiredPlaying: true);
}

class _Peer implements WatchPartyTransport {
  _Peer(this.id, this.mode) {
    container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(() => player),
        watchPartyProvider.overrideWith(
          () => WatchPartyController(stopwatch: clock.stopwatch()),
        ),
      ],
    );
    room = container.read(watchPartyProvider.notifier);
  }

  final String id;
  final WatchPartyConnectionMode mode;
  final player = _Player();
  _Decoder get decoder => player.decoder;
  late final ProviderContainer container;
  late final WatchPartyController room;
  final peers = <_Peer>[];
  final sent = <WatchPartyEvent>[];
  final incoming = StreamController<WatchPartyIncomingMessage>.broadcast();
  final links = StreamController<WatchPartyTransportUpdate>.broadcast();
  Duration delay = Duration.zero;

  void connection(WatchPartyConnectionStatus status) =>
      links.add(WatchPartyTransportUpdate(status));

  @override
  Stream<WatchPartyIncomingMessage> get messages => incoming.stream;
  @override
  Stream<WatchPartyTransportUpdate> get updates => links.stream;
  @override
  Stream<List<WatchPartyParticipant>> get participants => const Stream.empty();
  @override
  bool get isConnected => true;

  @override
  Future<void> send(
    WatchPartyEvent event, {
    String? targetParticipantId,
  }) async {
    sent.add(event);
    for (final peer in peers) {
      if (targetParticipantId != null && targetParticipantId != peer.id) {
        continue;
      }
      void deliver() => peer.incoming.add(
        WatchPartyIncomingMessage(
          WatchPartyEvent.fromJson(event.toJson()),
          senderParticipantId: mode == WatchPartyConnectionMode.selfHostedRelay
              ? id
              : null,
        ),
      );
      if (delay == Duration.zero) {
        deliver();
      } else {
        Timer(delay, deliver);
      }
    }
  }

  @override
  Future<void> disconnect({bool closeRoom = false}) async {
    await incoming.close();
    await links.close();
  }

  @override
  Future<void> resume() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in WatchPartyConnectionMode.values) {
    void scenario(String label, void Function(FakeAsync, _Peer, _Peer) run) {
      test(
        '$mode $label',
        () => fakeAsync((time) {
          SharedPreferences.setMockInitialValues({});
          final host = _Peer('host', mode);
          final guest = _Peer('guest', mode);
          host.peers.add(guest);
          guest.peers.add(host);
          host.room.debugConnect(host, WatchPartyRole.host, mode: mode);
          guest.room.debugConnect(guest, WatchPartyRole.guest, mode: mode);
          time.flushMicrotasks();
          host.room.setGuestPlaybackControlAllowed(true);
          time.flushMicrotasks();
          try {
            run(time, host, guest);
          } finally {
            for (final peer in [host, ...host.peers]) {
              unawaited(peer.room.leave());
              time.flushMicrotasks();
              peer.container.dispose();
            }
          }
        }),
      );
    }

    for (final requester in ['host', 'guest']) {
      scenario('$requester pause aligns everyone once at the host position', (
        time,
        host,
        guest,
      ) {
        if (mode == WatchPartyConnectionMode.selfHostedRelay) {
          final other = _Peer('other', mode);
          host.peers.add(other);
          other.peers.add(host);
          other.room.debugConnect(other, WatchPartyRole.guest, mode: mode);
          time.flushMicrotasks();
        }
        const position = Duration(milliseconds: 38100);
        host.decoder.state.value = host.decoder.state.value.copyWith(
          position: position,
        );
        for (final peer in host.peers) {
          peer.decoder.state.value = peer.decoder.state.value.copyWith(
            position: Duration(milliseconds: peer == guest ? 38500 : 21700),
          );
        }
        unawaited((requester == 'host' ? host : guest).player.pause());
        time.flushMicrotasks();
        expect(host.decoder.seeks, isEmpty);
        for (final peer in host.peers) {
          expect(peer.decoder.state.value.position, position);
          expect(peer.decoder.state.value.isPlaying, isFalse);
          expect(
            peer.sent.where((e) => e.type == WatchPartyEventType.seek),
            isEmpty,
          );
        }
        time.elapse(const Duration(seconds: 21));
        for (final peer in host.peers) {
          expect(peer.decoder.seeks, [position]);
        }
        unawaited(host.player.togglePlay());
        time.flushMicrotasks();
        for (final peer in [host, ...host.peers]) {
          expect(peer.decoder.state.value.isPlaying, isTrue);
        }
      });
    }

    scenario('a new Play supersedes a pending pause alignment', (
      time,
      host,
      guest,
    ) {
      guest.decoder.state.value = guest.decoder.state.value.copyWith(
        position: const Duration(seconds: 7),
      );
      guest.decoder.pauseGate = Completer<void>();
      unawaited(host.player.pause());
      time.flushMicrotasks();
      unawaited(host.player.togglePlay());
      guest.decoder.pauseGate!.complete();
      time.elapse(const Duration(milliseconds: 500));
      expect(guest.decoder.seeks, isEmpty);
      expect(guest.decoder.state.value.isPlaying, isTrue);
    });

    for (final requester in ['host', 'guest']) {
      scenario(
        '$requester pause is immediate and follows the final host frame',
        (time, host, guest) {
          host.decoder.pauseGate = Completer<void>();
          unawaited((requester == 'host' ? host : guest).player.pause());
          time.flushMicrotasks();
          expect(guest.decoder.state.value.isPlaying, isFalse);
          const frame = Duration(milliseconds: 450);
          host.decoder.state.value = host.decoder.state.value.copyWith(
            position: frame,
          );
          time.elapse(const Duration(milliseconds: 500));
          expect(guest.decoder.seeks, isEmpty);
          host.decoder.pauseGate!.complete();
          time.elapse(const Duration(milliseconds: 500));
          expect(host.decoder.state.value.isPlaying, isFalse);
          expect(guest.decoder.state.value.position, frame);
          time.elapse(const Duration(seconds: 21));
          expect(guest.decoder.seeks, [frame]);
        },
      );
    }

    scenario('a late native pause cannot turn into a play broadcast', (
      time,
      host,
      guest,
    ) {
      host.decoder.latePause = true;
      unawaited(host.player.togglePlay());
      time.flushMicrotasks();
      expect(host.sent.last.type, WatchPartyEventType.pause);
      time.elapse(const Duration(seconds: 1));
      host.decoder.report(false);
      time.elapse(const Duration(seconds: 21));
      expect(guest.decoder.commands, [false]);
      expect(
        host.sent.where(
          (e) => e.type == WatchPartyEventType.positionSync && e.isPlaying,
        ),
        isEmpty,
      );
    });

    scenario('a local tap during remote pause reaches the host', (
      time,
      host,
      guest,
    ) {
      guest.decoder.pauseGate = Completer<void>();
      unawaited(host.player.pause());
      time.flushMicrotasks();
      unawaited(guest.player.togglePlay());
      guest.decoder.pauseGate!.complete();
      time.flushMicrotasks();
      expect(host.decoder.state.value.isPlaying, isTrue);
      expect(guest.decoder.state.value.isPlaying, isTrue);
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.play),
        hasLength(1),
      );
    });

    scenario('an older heartbeat cannot undo a guest pause in transit', (
      time,
      host,
      guest,
    ) {
      guest.delay = const Duration(milliseconds: 400);
      // A heartbeat every second on WebRTC, every ten seconds on the relay.
      final period = mode == WatchPartyConnectionMode.defaultConnection
          ? 1
          : 10;
      for (var i = 0; i < period * 10 - 1; i++) {
        for (final peer in [host, guest]) {
          peer.decoder.state.value = peer.decoder.state.value.copyWith(
            position: Duration(milliseconds: 100 * i),
          );
        }
        time.elapse(const Duration(milliseconds: 100));
      }
      unawaited(guest.player.pause());
      time.elapse(const Duration(milliseconds: 200));
      expect(guest.decoder.commands, [false]);
      time.elapse(const Duration(seconds: 25));
      expect(host.decoder.state.value.isPlaying, isFalse);
      expect(guest.decoder.commands, [false]);
    });

    scenario('finishing a guest seek cannot undo a later host pause', (
      time,
      host,
      guest,
    ) {
      host.room.setGuestSeekAllowed(true);
      time.flushMicrotasks();
      host.decoder.seekGate = Completer<void>();
      unawaited(
        guest.player.seekBy(
          const Duration(seconds: 45),
          flushDelay: Duration.zero,
        ),
      );
      time.flushMicrotasks();
      expect(host.player.partySeeking, isTrue);
      unawaited(host.player.pause());
      time.flushMicrotasks();
      host.decoder.seekGate!.complete();
      time.flushMicrotasks();
      expect(host.decoder.state.value.isPlaying, isFalse);
      expect(guest.decoder.state.value.isPlaying, isFalse);
    });

    scenario('a guest pause during seek reaches everyone immediately', (
      time,
      host,
      guest,
    ) {
      host.decoder.seekGate = Completer<void>();
      unawaited(
        host.player.seekBy(
          const Duration(seconds: 55),
          flushDelay: Duration.zero,
        ),
      );
      time.flushMicrotasks();
      unawaited(guest.player.pause());
      time.flushMicrotasks();
      expect(host.decoder.state.value.isPlaying, isFalse);
      expect(host.sent.last.isPlaying, isFalse);
      expect(
        host.sent.last.type,
        isNot(WatchPartyEventType.permissionsChanged),
      );
      host.decoder.seekGate!.complete();
      time.flushMicrotasks();
      expect(guest.decoder.state.value.isPlaying, isFalse);
    });

    scenario('a locked guest stays locked during a remote operation', (
      time,
      host,
      guest,
    ) {
      host.room.setGuestPlaybackControlAllowed(false);
      guest.decoder.pauseGate = Completer<void>();
      unawaited(host.player.pause());
      time.flushMicrotasks();
      unawaited(guest.player.togglePlay());
      guest.decoder.pauseGate!.complete();
      time.flushMicrotasks();
      expect(guest.decoder.commands, [false]);
    });

    scenario('rapid guest taps do not replay earlier acknowledgements', (
      time,
      host,
      guest,
    ) {
      host.delay = const Duration(milliseconds: 180);
      for (var i = 0; i < 21; i++) {
        unawaited(guest.player.togglePlay());
        time.elapse(const Duration(milliseconds: 20));
      }
      time.elapse(const Duration(seconds: 12));
      expect(guest.decoder.commands, List.generate(21, (i) => i.isOdd));
      expect(host.decoder.commands, guest.decoder.commands);
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.helloRequest),
        hasLength(1),
      );
    });

    scenario(
      'late video playback is stopped locally without a broadcast loop',
      (time, host, guest) {
        unawaited(guest.player.pause());
        time.flushMicrotasks();
        host.decoder.report(true);
        guest.decoder.report(true);
        time.elapse(const Duration(seconds: 2));
        for (final peer in [host, guest]) {
          expect(peer.decoder.state.value.isPlaying, isFalse);
          expect(peer.decoder.commands, [false, false]);
        }
        expect(
          guest.sent.where((e) => e.type == WatchPartyEventType.pause),
          hasLength(1),
        );
      },
    );

    scenario('a slow remote play cannot swallow a local pause', (
      time,
      host,
      guest,
    ) {
      unawaited(host.player.pause());
      time.flushMicrotasks();
      guest.decoder.playGate = Completer<void>();
      unawaited(host.player.togglePlay());
      time.flushMicrotasks();
      unawaited(guest.player.togglePlay());
      time.flushMicrotasks();
      guest.decoder.playGate!.complete();
      time.elapse(const Duration(seconds: 22));
      expect(guest.decoder.commands, [false, true, false]);
      expect(host.decoder.commands, [false, true, false]);
    });

    if (mode == WatchPartyConnectionMode.selfHostedRelay) {
      scenario('all guests follow the last command received by the host', (
        time,
        host,
        guest,
      ) {
        final other = _Peer('other', mode);
        host.peers.add(other);
        other.peers.add(host);
        other.room.debugConnect(other, WatchPartyRole.guest, mode: mode);
        time.flushMicrotasks();
        host.delay = const Duration(milliseconds: 100);
        other.delay = const Duration(milliseconds: 180);
        guest.delay = const Duration(milliseconds: 40);
        for (var i = 0; i < 100; i++) {
          unawaited(other.player.togglePlay());
          time.elapse(const Duration(milliseconds: 30));
          unawaited(guest.player.togglePlay());
          time.elapse(const Duration(milliseconds: 300));
          for (final peer in [host, guest, other]) {
            expect(
              peer.decoder.state.value.isPlaying,
              i.isOdd,
              reason: 'round $i, ${peer.id}',
            );
          }
        }
        unawaited(other.player.pause());
        time.elapse(const Duration(minutes: 1));
        for (final peer in [host, guest, other]) {
          expect(peer.decoder.state.value.isPlaying, isFalse);
        }
      });
    }

    scenario('a pause during reconnect survives the first playing snapshot', (
      time,
      host,
      guest,
    ) {
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      time.flushMicrotasks();
      unawaited(guest.player.pause());
      time.flushMicrotasks();
      expect(host.decoder.commands, isEmpty);
      guest.connection(WatchPartyConnectionStatus.connected);
      time.elapse(const Duration(seconds: 11));
      expect(guest.decoder.commands, [false]);
      expect(host.decoder.commands, [false]);
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.pause),
        hasLength(1),
      );
    });

    scenario('only the latest tap while awaiting a snapshot is sent', (
      time,
      host,
      guest,
    ) {
      host.delay = const Duration(milliseconds: 100);
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      guest.connection(WatchPartyConnectionStatus.connected);
      time.flushMicrotasks();
      for (var i = 0; i < 3; i++) {
        unawaited(guest.player.togglePlay());
        time.flushMicrotasks();
      }
      expect(host.decoder.commands, isEmpty);
      time.elapse(const Duration(milliseconds: 300));
      expect(host.decoder.commands, [false]);
      expect(guest.decoder.commands, [false, true, false]);
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.pause),
        hasLength(1),
      );
    });

    scenario('a disconnected guest can resume a paused room', (
      time,
      host,
      guest,
    ) {
      unawaited(host.player.pause());
      time.flushMicrotasks();
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      time.flushMicrotasks();
      unawaited(guest.player.togglePlay());
      time.flushMicrotasks();
      guest.connection(WatchPartyConnectionStatus.connected);
      time.flushMicrotasks();
      expect(host.decoder.commands, [false, true]);
      expect(guest.decoder.commands, [false, true]);
    });

    scenario('a pause lost on the broken connection is recovered once', (
      time,
      host,
      guest,
    ) {
      guest.peers.clear();
      unawaited(guest.player.pause());
      time.flushMicrotasks();
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      time.flushMicrotasks();
      guest.peers.add(host);
      guest.connection(WatchPartyConnectionStatus.connected);
      time.elapse(const Duration(seconds: 11));
      expect(host.decoder.commands, [false]);
      expect(guest.decoder.commands, [false]);
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.pause),
        hasLength(2),
      );
    });

    scenario('a revoked guest never resends a disconnected command', (
      time,
      host,
      guest,
    ) {
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      time.flushMicrotasks();
      unawaited(guest.player.pause());
      host.room.setGuestPlaybackControlAllowed(false);
      time.flushMicrotasks();
      guest.connection(WatchPartyConnectionStatus.connected);
      time.flushMicrotasks();
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.pause),
        isEmpty,
      );
      expect(guest.decoder.state.value.isPlaying, isTrue);
      expect(host.decoder.commands, isEmpty);
    });

    scenario('a new episode invalidates a disconnected pause', (
      time,
      host,
      guest,
    ) {
      guest.connection(WatchPartyConnectionStatus.reconnecting);
      time.flushMicrotasks();
      unawaited(guest.player.pause());
      guest.peers.clear();
      guest.connection(WatchPartyConnectionStatus.connected);
      time.flushMicrotasks();
      final last = host.sent.last;
      guest.incoming.add(
        WatchPartyIncomingMessage(
          WatchPartyEvent(
            type: WatchPartyEventType.stateSnapshot,
            permissions: const WatchPartyPermissions(canControlPlayback: true),
            isPlaying: true,
          ).ordered(last.epoch!, last.sequence! + 1, 1),
        ),
      );
      time.flushMicrotasks();
      expect(
        guest.sent.where((e) => e.type == WatchPartyEventType.pause),
        isEmpty,
      );
      expect(guest.decoder.state.value.isPlaying, isTrue);
    });

    for (final playing in [true, false]) {
      scenario('revoke control while a tap is in flight (playing=$playing)', (
        time,
        host,
        guest,
      ) {
        if (!playing) {
          unawaited(host.player.pause());
          time.flushMicrotasks();
        }
        guest.delay = const Duration(milliseconds: 150);
        unawaited(guest.player.togglePlay());
        time.flushMicrotasks();
        expect(guest.decoder.state.value.isPlaying, !playing);
        host.room.setGuestPlaybackControlAllowed(false);
        time.elapse(const Duration(milliseconds: 350));
        expect(host.decoder.state.value.isPlaying, playing);
        expect(guest.decoder.state.value.isPlaying, playing);
      });
    }

    void stall(FakeAsync time, _Peer host, bool value) {
      host.incoming.add(
        WatchPartyIncomingMessage(
          WatchPartyEvent(
            type: WatchPartyEventType.helloRequest,
            buffering: value,
            sourceRevision: 0,
          ),
          senderParticipantId: 'other',
        ),
      );
      time.flushMicrotasks();
    }

    for (final byGuest in [false, true]) {
      scenario('buffering clears during a seek (guest=$byGuest)', (
        time,
        host,
        guest,
      ) {
        host.room.setGuestSeekAllowed(true);
        time.flushMicrotasks();
        stall(time, host, true);
        expect(guest.container.read(watchPartyProvider).waiting, isTrue);
        host.decoder.seekGate = Completer<void>();
        unawaited(
          (byGuest ? guest : host).player.seekBy(
            const Duration(seconds: 40),
            flushDelay: Duration.zero,
          ),
        );
        time.flushMicrotasks();
        expect(host.player.partySeeking, isTrue);
        stall(time, host, false);
        host.decoder.seekGate!.complete();
        time.flushMicrotasks();
        for (final peer in [host, guest]) {
          expect(peer.container.read(watchPartyProvider).waiting, isFalse);
          expect(peer.decoder.state.value.isPlaying, isTrue);
          expect(peer.decoder.state.value.position.inSeconds, 40);
        }
      });
    }

    scenario('manual pause during a wait cancels automatic resume', (
      time,
      host,
      guest,
    ) {
      guest.decoder.state.value = guest.decoder.state.value.copyWith(
        position: const Duration(milliseconds: 400),
      );
      stall(time, host, true);
      expect(host.container.read(watchPartyProvider).waiting, isTrue);
      unawaited(host.player.pause());
      time.flushMicrotasks();
      stall(time, host, false);
      time.elapse(const Duration(seconds: 21));
      expect(host.decoder.commands, [false]);
      expect(guest.decoder.commands, [false]);
      expect(guest.decoder.seeks, [Duration.zero]);
    });
  }
}
