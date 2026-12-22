import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/domain/legacy_js_models.dart';
import 'package:mirushin/features/addons/domain/legacy_js_parsers.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/watch/domain/stream_identity.dart';
import 'package:mirushin/features/watch_party/domain/party_sync.dart';

void main() {
  test('stale and impossible samples never confirm playback progress', () {
    for (final speed in [1.0, 2.0]) {
      final progress = PartyProgress();
      const start = Duration(seconds: 627);
      progress.observe(0, start, speed);
      expect(progress.observe(10000, start, speed), isFalse);
      expect(
        progress.observe(
          20000,
          start + const Duration(milliseconds: 40),
          speed,
        ),
        isFalse,
      );
      expect(
        progress.observe(30000, const Duration(seconds: 1327), speed),
        isFalse,
      );
      expect(
        progress.observe(
          40000,
          Duration(seconds: 1327 + 10 * speed.toInt()),
          speed,
        ),
        isTrue,
      );
    }
  });
  test(
    'frozen playing clock with full buffer enters waiting even without waiting callback',
    () {
      final monitor = PartyBufferMonitor();
      const engine = PlayerEngineState(
        isInitialized: true,
        isPlaying: true,
        buffered: [
          PlayerBufferedRange(start: Duration.zero, end: Duration(seconds: 30)),
        ],
      );
      bool step(int ms, PlayerEngineState e) => monitor.sample(
        Duration(milliseconds: ms),
        e,
        pending: false,
        playing: e.isPlaying,
        seeking: false,
        pausedReadiness: e.isPlaying
            ? null
            : PausedMediaReadiness.canPlayThrough,
      );
      expect(step(0, engine), isFalse);
      expect(step(3001, engine), isTrue);
      expect(step(6000, engine.copyWith(isPlaying: false)), isTrue);
      // A late pause callback can revise the final frame in both directions.
      final paused = engine.copyWith(isPlaying: false);
      expect(
        step(
          6250,
          paused.copyWith(position: const Duration(milliseconds: 120)),
        ),
        isTrue,
      );
      expect(step(6500, paused), isTrue);
      expect(monitor.advancing(const Duration(milliseconds: 6500)), isFalse);
      expect(
        step(7000, engine.copyWith(position: const Duration(seconds: 1))),
        isFalse,
      );
    },
  );
  test('a frozen clock without data recovers on a fresh playable range', () {
    final monitor = PartyBufferMonitor();
    const playing = PlayerEngineState(isInitialized: true, isPlaying: true);
    bool sample(int ms, PlayerEngineState e) => monitor.sample(
      Duration(milliseconds: ms),
      e,
      pending: false,
      playing: e.isPlaying,
      seeking: false,
    );
    expect(sample(0, playing), isFalse);
    expect(sample(3100, playing), isTrue);
    final paused = playing.copyWith(isPlaying: false);
    expect(sample(4000, paused), isTrue);
    expect(
      sample(
        5100,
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

  test('ordered snapshots fill gaps without replaying older commands', () {
    final order = PartyMessageOrder();
    const epoch = 'sample-party-epoch';
    expect(order.accept('host', epoch, 1), isTrue);
    expect(order.accept('host', epoch, 1), isFalse);
    expect(order.gap('host', 3), isTrue);
    expect(order.accept('host', epoch, 3), isTrue);
    expect(order.accept('host', epoch, 2, refresh: true), isFalse);
    expect(order.accept('host', epoch, 3, refresh: true), isTrue);
    expect(order.accept('host', 'another-party-epoch', 5), isFalse);
  });
  test(
    'Legacy JS server identity survives reordering, quality and link changes',
    () {
      const episode = LegacyJsEpisode(
        number: 1,
        href: '/ep',
        title: '',
        image: '',
        description: '',
        duration: '',
      );
      LegacyJsStreamCandidate candidate(String title, {String? voice}) =>
          LegacyJsStreamCandidate(
            title: title,
            voiceover: voice,
            url: 'https://local.invalid/stream.mp4',
          );
      final bundle = parseLegacyJsStreamBundle(
        LegacyJsResolvedStreams(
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

  test('WebKit can finish a paused seek before updating buffered ranges', () {
    final monitor = PartyBufferMonitor();
    const target = PlayerEngineState(
      isInitialized: true,
      isPlaying: true,
      position: Duration(seconds: 21),
      buffered: [
        PlayerBufferedRange(start: Duration.zero, end: Duration(seconds: 9)),
      ],
    );
    bool sample(
      int ms, {
      bool paused = false,
      PausedMediaReadiness? readiness,
    }) => monitor.sample(
      Duration(milliseconds: ms),
      target.copyWith(isPlaying: !paused),
      pending: false,
      playing: !paused,
      seeking: false,
      pausedReadiness: readiness,
    );
    expect(sample(0), isFalse);
    expect(sample(3250), isTrue);
    expect(sample(3500, paused: true), isTrue);
    expect(
      sample(4000, paused: true, readiness: PausedMediaReadiness.waiting),
      isTrue,
    );
    expect(
      sample(
        5000,
        paused: true,
        readiness: PausedMediaReadiness.canPlayThrough,
      ),
      isFalse,
    );
  });

  test(
    'Chromium canplay needs data at the playhead despite stale buffering',
    () {
      final monitor = PartyBufferMonitor();
      bool sample(int ms, int endMs, PausedMediaReadiness readiness) =>
          monitor.sample(
            Duration(milliseconds: ms),
            PlayerEngineState(
              isInitialized: true,
              isPlaying: ms <= 1500,
              isBuffering: true,
              position: const Duration(milliseconds: 2299),
              buffered: [
                PlayerBufferedRange(
                  start: Duration.zero,
                  end: Duration(milliseconds: endMs),
                ),
              ],
            ),
            pending: false,
            playing: ms <= 1500,
            seeking: false,
            pausedReadiness: ms <= 1500 ? null : readiness,
          );
      expect(sample(0, 3203, PausedMediaReadiness.waiting), isFalse);
      expect(sample(1500, 3203, PausedMediaReadiness.waiting), isTrue);
      expect(sample(2000, 3203, PausedMediaReadiness.waiting), isTrue);
      expect(sample(2250, 2400, PausedMediaReadiness.canPlay), isTrue);
      expect(sample(2500, 4686, PausedMediaReadiness.canPlay), isFalse);
    },
  );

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
