import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/sora_models.dart';
import 'package:mirushin/features/addons/domain/sora_parsers.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/watch/domain/stream_identity.dart';
import 'package:mirushin/features/watch_party/domain/party_sync.dart';

void main() {
  test(
    'Sora server identity survives reordering, quality and link changes',
    () {
      const episode = SoraEpisode(
        number: 1,
        href: '/ep',
        title: '',
        image: '',
        description: '',
        duration: '',
      );
      SoraStreamCandidate candidate(String title, {String? voice}) =>
          SoraStreamCandidate(
            title: title,
            voiceover: voice,
            url: 'https://local.invalid/stream.mp4',
          );
      final bundle = parseSoraStreamBundle(
        SoraResolvedStreams(
          addonId: 'local',
          episode: episode,
          raw: null,
          candidates: [
            candidate('SubVost (CVH) 1080p'),
            candidate('SHIZA Project (CVH) 720p'),
            candidate('SHIZA Project (CVH) 1080p'),
            candidate('Provider', voice: 'Dub'),
            candidate('Provider', voice: 'Sub'),
          ],
        ),
      );
      final key = streamIdentity(' shiza   PROJECT (CVH) ', null);
      final selected = exactStream(bundle, key);
      expect(selected?.id, 'server_1');
      expect(
        exactStream(bundle, streamIdentity('SHIZA Project (OTHER)', null)),
        isNull,
      );
      final sub = exactStream(bundle, streamIdentity('Provider', 'Sub'));
      expect(bundle.withServer(sub!).selectedVoiceOver?.label, 'Sub');
      expect(
        safeStreamLabel('https://private.example.com/?key=secret', null),
        isNot(contains('secret')),
      );
    },
  );

  test(
    'brief stalls, pauses, seeks and steady progress never pause the room',
    () {
      final monitor = PartyBufferMonitor();
      const loading = PlayerEngineState(isInitialized: true, isBuffering: true);
      bool sample(
        int ms,
        PlayerEngineState engine, {
        bool seek = false,
        bool playing = true,
      }) => monitor.sample(
        Duration(milliseconds: ms),
        engine,
        pending: false,
        playing: playing,
        seeking: seek,
      );
      expect(sample(0, loading), isFalse);
      expect(sample(1450, loading), isFalse);
      expect(sample(1500, loading.copyWith(isBuffering: false)), isFalse);
      expect(sample(4000, loading, seek: true), isFalse);
      expect(sample(6500, loading, seek: true), isFalse);
      expect(sample(8000, loading, playing: false), isFalse);
      expect(sample(11000, loading, playing: false), isFalse);
      expect(sample(12000, loading), isFalse);
      expect(
        sample(13500, loading.copyWith(position: const Duration(seconds: 1))),
        isFalse,
      );
    },
  );

  test('a pause event alone does not release a stalled browser player', () {
    final monitor = PartyBufferMonitor();
    const loading = PlayerEngineState(isInitialized: true, isBuffering: true);
    bool sample(int ms, PlayerEngineState engine) => monitor.sample(
      Duration(milliseconds: ms),
      engine,
      pending: false,
      playing: ms <= 1500,
      seeking: false,
    );
    expect(sample(0, loading), isFalse);
    expect(sample(1500, loading), isTrue);
    const paused = PlayerEngineState(isInitialized: true);
    expect(sample(75000, paused), isTrue);
    expect(
      sample(
        76000,
        paused.copyWith(
          buffered: const [
            PlayerBufferedRange(
              start: Duration.zero,
              end: Duration(seconds: 2),
            ),
          ],
        ),
      ),
      isFalse,
    );
  });

  test('seek-only correction needs sustained drift and a new host sample', () {
    final monitor = PartyDriftMonitor();
    PartyCorrection sample(int ms, int sentAt, int drift) => monitor.sample(
      Duration(milliseconds: drift),
      now: Duration(milliseconds: ms),
      sentAt: sentAt,
      supportsSeamlessRateChanges: false,
    );
    expect(sample(0, 0, 1700), PartyCorrection.none);
    expect(sample(250, 250, 1700), PartyCorrection.none);
    expect(sample(500, 500, 1499), PartyCorrection.none);
    expect(sample(1000, 1000, 1600), PartyCorrection.none);
    expect(sample(3000, 1000, 5100), PartyCorrection.none);
    expect(sample(4000, 4000, -1600), PartyCorrection.none);
    expect(sample(5000, 5000, -1500), PartyCorrection.seek);
    expect(sample(5250, 5000, -1500), PartyCorrection.none);
    monitor.reset();
    expect(sample(6500, 6500, -1600), PartyCorrection.none);
    expect(sample(23000, 23000, -1600), PartyCorrection.none);
    expect(sample(33000, 33000, -1600), PartyCorrection.seek);
  });

  test('drift boundaries and adjustment directions', () {
    for (final sign in [1, -1]) {
      expect(
        partyCorrection(Duration(milliseconds: sign * 999)),
        PartyCorrection.none,
      );
      for (final ms in [1000, 2300, 3000]) {
        expect(
          partyCorrection(Duration(milliseconds: sign * ms)),
          sign > 0 ? PartyCorrection.faster : PartyCorrection.slower,
        );
      }
      expect(
        partyCorrection(Duration(milliseconds: sign * 3001)),
        PartyCorrection.seek,
      );
    }
  });
}
