import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/domain/playback_attempt_plan.dart';
import 'package:mirushin/features/player/domain/player_models.dart';

void main() {
  test('guarded addon routes keep only one attempt per available engine', () {
    final attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );
    expect(guardedPlaybackAttempts(attempts).map((a) => a.backend), [
      PlayerBackend.mpv,
      PlayerBackend.fvp,
    ]);
    expect(
      guardedPlaybackAttempts(attempts).every((a) => a.disableProxy),
      isTrue,
    );
  });

  List<String> labels(List<PlaybackAttempt> attempts) {
    return attempts.map((PlaybackAttempt attempt) => attempt.label).toList();
  }

  test('Auto uses the exact MPV then FVP proxy/direct order', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );

    expect(labels(attempts), <String>[
      'MPV + local proxy',
      'MPV + direct',
      'FVP + local proxy',
      'FVP + direct',
    ]);
  });

  test('proven next-episode route moves first without losing fallbacks', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );

    expect(
      labels(
        prioritizePlaybackAttempt(
          attempts,
          const PlaybackRouteHint(backend: PlayerBackend.fvp, direct: true),
        ),
      ),
      <String>[
        'FVP + direct',
        'MPV + local proxy',
        'MPV + direct',
        'FVP + local proxy',
      ],
    );
    expect(labels(attempts).first, 'MPV + local proxy');
  });

  test('unavailable next-episode hint cannot bypass route capabilities', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: false,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: false,
    );

    expect(
      labels(
        prioritizePlaybackAttempt(
          attempts,
          const PlaybackRouteHint(backend: PlayerBackend.mpv, direct: true),
        ),
      ),
      <String>['FVP + local proxy'],
    );
  });

  test('Auto skips MPV when the platform does not provide it', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: false,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );

    expect(labels(attempts), <String>['FVP + local proxy', 'FVP + direct']);
  });

  test('an explicit backend does not silently switch backend', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.fvp,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );

    expect(labels(attempts), <String>['FVP + local proxy', 'FVP + direct']);
  });

  test('routes that cannot be used by the source are omitted', () {
    final List<PlaybackAttempt> directOnly = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: false,
      directEligible: true,
    );
    final List<PlaybackAttempt> proxyOnly = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: true,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: false,
    );

    expect(labels(directOnly), <String>['MPV + direct', 'FVP + direct']);
    expect(labels(proxyOnly), <String>[
      'MPV + local proxy',
      'FVP + local proxy',
    ]);
  });

  test('backend-specific route capabilities omit impossible fallbacks', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: false,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
      fvpProxyEligible: true,
      fvpDirectEligible: false,
    );

    expect(labels(attempts), <String>['FVP + local proxy']);
  });

  test('web receives one browser-native direct attempt', () {
    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: false,
      fvpAvailable: false,
      proxyEligible: false,
      directEligible: true,
      usesBrowserBackend: true,
    );

    expect(labels(attempts), <String>['browser + direct']);
  });

  test('downloaded HLS is eligible for proxy and direct fallback', () {
    const String url =
        'file:///Users/example/Library/Application%20Support/MiruShin/'
        'downloads/title/episode/index.m3u8';

    expect(isLocalSegmentedPlaybackSource(url), isTrue);
    expect(
      isPlaybackSourceProxyEligible(
        url: url,
        inlineDash: false,
        usesBrowserBackend: false,
      ),
      isTrue,
    );

    final List<PlaybackAttempt> attempts = buildPlaybackAttemptPlan(
      preference: PlayerBackend.auto,
      mpvAvailable: false,
      fvpAvailable: true,
      proxyEligible: true,
      directEligible: true,
    );
    expect(labels(attempts), <String>['FVP + local proxy', 'FVP + direct']);
  });

  test('downloaded HLS prefers disk playback and keeps FVP fallbacks', () {
    expect(
      labels(
        buildDownloadedHlsAttemptPlan(
          preference: PlayerBackend.auto,
          mpvAvailable: true,
          fvpAvailable: true,
        ),
      ),
      ['MPV + direct', 'FVP + local proxy', 'FVP + direct'],
    );
    expect(
      labels(
        buildDownloadedHlsAttemptPlan(
          preference: PlayerBackend.fvp,
          mpvAvailable: true,
          fvpAvailable: true,
        ),
      ),
      ['FVP + local proxy', 'MPV + direct', 'FVP + direct'],
    );
    expect(
      labels(
        buildDownloadedHlsAttemptPlan(
          preference: PlayerBackend.mpv,
          mpvAvailable: false,
          fvpAvailable: true,
        ),
      ),
      ['FVP + local proxy', 'FVP + direct'],
    );
  });

  test('ordinary local files do not start a redundant proxy', () {
    const String url = 'file:///downloads/title/episode/video.mp4';

    expect(isLocalSegmentedPlaybackSource(url), isFalse);
    expect(
      isPlaybackSourceProxyEligible(
        url: url,
        inlineDash: false,
        usesBrowserBackend: false,
      ),
      isFalse,
    );
  });
}
