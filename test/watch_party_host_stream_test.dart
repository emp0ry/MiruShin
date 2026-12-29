import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/player/application/playback_controller.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/watch_party/application/watch_party_controller.dart';
import 'package:mirushin/features/watch_party/data/watch_party_transport.dart';
import 'package:mirushin/features/watch_party/domain/watch_party_models.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sharedVoiceover = VoiceOverTrack(id: 'shared', label: 'Shared');
const _privateVoiceover = VoiceOverTrack(id: 'personal', label: 'Personal');
const _server = MediaServer(
  id: 'server',
  name: 'Source',
  sourceName: 'Module',
  url: 'https://video.example/episode.mp4',
  voiceovers: [_sharedVoiceover, _privateVoiceover],
);

class _HostPlayer extends PlaybackController {
  PlaybackState _episode(double number) => PlaybackState(
    item: MediaPlaybackItem(
      id: 'series',
      title: 'Series',
      mediaType: MediaType.anime,
      servers: const [_server],
      episodeNumber: number,
      externalIds: {
        LegacyJsNames.addonId: 'module',
        LegacyJsNames.episodeHref: '/episode/$number',
      },
    ),
    server: _server,
    voiceover: _sharedVoiceover,
  );

  @override
  PlaybackState build() => _episode(1);

  void selectSameNamedMirror() {
    state = state.copyWith(
      server: const MediaServer(
        id: 'private-mirror',
        name: 'Source',
        sourceName: 'Module',
        url: 'https://mirror.example/episode.mp4',
        voiceovers: [_sharedVoiceover, _privateVoiceover],
      ),
    );
  }

  void advanceEpisode() {
    state = _episode(2);
  }

  String? get voiceoverId => state.voiceover?.id;
}

class _Transport implements WatchPartyTransport {
  final incoming = StreamController<WatchPartyIncomingMessage>.broadcast();
  final connection = StreamController<WatchPartyTransportUpdate>.broadcast();
  final snapshots = <WatchPartyEvent>[];

  @override
  Stream<WatchPartyIncomingMessage> get messages => incoming.stream;

  @override
  Stream<WatchPartyTransportUpdate> get updates => connection.stream;

  @override
  Stream<List<WatchPartyParticipant>> get participants => const Stream.empty();

  @override
  bool get isConnected => true;

  @override
  Future<void> send(
    WatchPartyEvent event, {
    String? targetParticipantId,
  }) async {
    if (event.type == WatchPartyEventType.stateSnapshot) snapshots.add(event);
  }

  void receive(WatchPartyEvent event) {
    incoming.add(
      WatchPartyIncomingMessage(event, senderParticipantId: 'new-guest'),
    );
  }

  @override
  Future<void> disconnect({bool closeRoom = false}) async {
    await incoming.close();
    await connection.close();
  }

  @override
  Future<void> resume() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mode in WatchPartyConnectionMode.values) {
    test('host can change streams privately in ${mode.name}', () async {
      SharedPreferences.setMockInitialValues({});
      final player = _HostPlayer();
      final transport = _Transport();
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => player)],
      );
      final room = container.read(watchPartyProvider.notifier);
      room.debugConnect(transport, WatchPartyRole.host, mode: mode);
      addTearDown(() async {
        await room.leave();
        container.dispose();
      });

      Future<WatchPartyEvent> joinSnapshot() async {
        transport.receive(
          WatchPartyEvent(type: WatchPartyEventType.helloRequest),
        );
        await Future<void>.delayed(Duration.zero);
        return transport.snapshots.last;
      }

      final initial = await joinSnapshot();
      expect(initial.source?.voiceoverId, 'shared');
      // Identical public names and voiceovers do not imply identical servers.
      player.selectSameNamedMirror();
      expect((await joinSnapshot()).source?.serverId, 'server');
      final sent = transport.snapshots.length;

      await player.switchVoiceover(_privateVoiceover, localOnly: true);
      expect(player.voiceoverId, 'personal');
      expect(transport.snapshots, hasLength(sent));
      expect((await joinSnapshot()).source?.voiceoverId, 'shared');

      transport.receive(
        WatchPartyEvent(
          type: WatchPartyEventType.streamChangeRequested,
          sourceRevision: initial.sourceRevision,
          source: initial.source!.withStream(
            const PartyStreamChoice('rejected', 'Rejected'),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.snapshots.last.source?.voiceoverId, 'shared');
      expect(player.voiceoverId, 'personal');

      for (final status in [
        WatchPartyConnectionStatus.reconnecting,
        WatchPartyConnectionStatus.connected,
      ]) {
        transport.connection.add(WatchPartyTransportUpdate(status));
        await Future<void>.delayed(Duration.zero);
      }
      final reconnected = transport.snapshots.last;
      expect(reconnected.source?.voiceoverId, 'shared');
      expect(reconnected.sourceRevision, initial.sourceRevision);

      await player.switchVoiceover(_privateVoiceover);
      final published = transport.snapshots.last;
      expect(published.source?.voiceoverId, 'personal');
      expect(published.sourceRevision, initial.sourceRevision! + 1);

      await player.switchVoiceover(_sharedVoiceover, localOnly: true);
      player.advanceEpisode();
      room.onHostSourceChanged(userInitiated: false);
      final episode = await joinSnapshot();
      expect(episode.source?.episodeNumber, 2);
      expect(episode.source?.voiceoverId, 'shared');
      expect(episode.sourceRevision, initial.sourceRevision! + 2);
    });
  }
}
