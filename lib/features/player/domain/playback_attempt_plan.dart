import 'player_models.dart';

enum PlaybackRoute { localProxy, direct }

class PlaybackAttempt {
  const PlaybackAttempt({required this.backend, required this.route});

  final PlayerBackend backend;
  final PlaybackRoute route;

  bool get disableProxy => route == PlaybackRoute.direct;

  String get label {
    final String backendLabel = backend == PlayerBackend.auto
        ? 'browser'
        : backend.name.toUpperCase();
    final String routeLabel = route == PlaybackRoute.localProxy
        ? 'local proxy'
        : 'direct';
    return '$backendLabel + $routeLabel';
  }
}

/// Some catalogs advertise an HD file even for SD-only episodes. Stay
/// on the same server and strictly decrease resolution to avoid retry loops.
StreamQuality? lowerWebMp4Quality(MediaServer server, StreamQuality current) {
  if (server.addonMedia != null || server.headers.isNotEmpty) return null;

  Uri? media(StreamQuality q) {
    if (q.isAuto || q.headers.isNotEmpty) return null;
    final url = Uri.tryParse(q.url);
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        !url.path.toLowerCase().endsWith('.mp4')) {
      return null;
    }
    return url;
  }

  int? height(StreamQuality q) =>
      q.height ??
      int.tryParse(
        RegExp(r'^(\d{3,4})[pP]$').firstMatch(q.label)?.group(1) ?? '',
      );
  final source = media(current);
  final ceiling = height(current);
  if (source == null || ceiling == null) return null;

  StreamQuality? best;
  var bestHeight = 0;
  for (final q in server.qualities) {
    final h = height(q);
    if (h == null || h >= ceiling || h <= bestHeight) continue;
    final url = media(q);
    if (url == null || url.origin != source.origin || url == source) continue;
    best = q;
    bestHeight = h;
  }
  return best;
}

/// Prefer a previously proven route without bypassing source/platform
/// capability filtering or removing any of the normal fallback attempts.
List<PlaybackAttempt> prioritizePlaybackAttempt(
  List<PlaybackAttempt> attempts,
  PlaybackRouteHint? hint,
) {
  if (hint == null || attempts.length < 2) return attempts;
  final int index = attempts.indexWhere(
    (PlaybackAttempt attempt) =>
        attempt.backend == hint.backend && attempt.disableProxy == hint.direct,
  );
  if (index <= 0) return attempts;
  return <PlaybackAttempt>[
    attempts[index],
    ...attempts.take(index),
    ...attempts.skip(index + 1),
  ];
}

/// Whether [url] is downloaded segmented media represented by a local HLS
/// playlist. Downloaded DASH presentations use the same `.m3u8` container, so
/// this intentionally classifies by the stored URL rather than stream type.
bool isLocalSegmentedPlaybackSource(String url) {
  final Uri? uri = Uri.tryParse(url);
  return uri?.scheme.toLowerCase() == 'file' &&
      (uri?.path.toLowerCase().endsWith('.m3u8') ?? false);
}

/// Whether a playback source can use MiruShin's loopback media proxy.
///
/// Local HLS needs this route too: some native backends accept its segments
/// over HTTP but reject the exact same playlist when opened as a `file://` URL.
bool isPlaybackSourceProxyEligible({
  required String url,
  required bool inlineDash,
  required bool usesBrowserBackend,
}) {
  if (usesBrowserBackend) return false;
  final String scheme = Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
  return scheme == 'http' ||
      scheme == 'https' ||
      inlineDash ||
      isLocalSegmentedPlaybackSource(url);
}

/// Downloaded HLS can normally be read straight off disk by MPV. Keep FVP as
/// a separate fallback for playlists whose timestamps a particular MPV build
/// cannot decode. A manual backend choice still gets the first attempt.
List<PlaybackAttempt> buildDownloadedHlsAttemptPlan({
  required PlayerBackend preference,
  required bool mpvAvailable,
  required bool fvpAvailable,
}) {
  const mpv = PlaybackAttempt(
    backend: PlayerBackend.mpv,
    route: PlaybackRoute.direct,
  );
  const fvpProxy = PlaybackAttempt(
    backend: PlayerBackend.fvp,
    route: PlaybackRoute.localProxy,
  );
  const fvpDirect = PlaybackAttempt(
    backend: PlayerBackend.fvp,
    route: PlaybackRoute.direct,
  );
  final fvpFirst = preference == PlayerBackend.fvp;
  return [
    if (mpvAvailable && !fvpFirst) mpv,
    if (fvpAvailable) fvpProxy,
    if (mpvAvailable && fvpFirst) mpv,
    if (fvpAvailable) fvpDirect,
  ];
}

/// Produces one immutable, deterministic attempt sequence for a stream open.
///
/// Auto prefers MPV and exhausts its proxy/direct routes before trying FVP.
/// An explicitly selected backend stays explicit. If a persisted backend is
/// unavailable on the current platform (MPV on Linux), the available native
/// backend is used instead. Web has one browser-native direct attempt.
List<PlaybackAttempt> buildPlaybackAttemptPlan({
  required PlayerBackend preference,
  required bool mpvAvailable,
  required bool fvpAvailable,
  required bool proxyEligible,
  required bool directEligible,
  bool? mpvProxyEligible,
  bool? mpvDirectEligible,
  bool? fvpProxyEligible,
  bool? fvpDirectEligible,
  bool usesBrowserBackend = false,
}) {
  if (usesBrowserBackend) {
    return const <PlaybackAttempt>[
      PlaybackAttempt(backend: PlayerBackend.auto, route: PlaybackRoute.direct),
    ];
  }

  final List<PlayerBackend> backends = switch (preference) {
    PlayerBackend.auto => <PlayerBackend>[
      if (mpvAvailable) PlayerBackend.mpv,
      if (fvpAvailable) PlayerBackend.fvp,
    ],
    PlayerBackend.mpv => <PlayerBackend>[
      if (mpvAvailable) PlayerBackend.mpv,
      if (!mpvAvailable && fvpAvailable) PlayerBackend.fvp,
    ],
    PlayerBackend.fvp => <PlayerBackend>[
      if (fvpAvailable) PlayerBackend.fvp,
      if (!fvpAvailable && mpvAvailable) PlayerBackend.mpv,
    ],
  };

  return <PlaybackAttempt>[
    for (final PlayerBackend backend in backends) ...<PlaybackAttempt>[
      if (proxyEligible &&
          switch (backend) {
            PlayerBackend.mpv => mpvProxyEligible ?? true,
            PlayerBackend.fvp => fvpProxyEligible ?? true,
            PlayerBackend.auto => true,
          })
        PlaybackAttempt(backend: backend, route: PlaybackRoute.localProxy),
      if (directEligible &&
          switch (backend) {
            PlayerBackend.mpv => mpvDirectEligible ?? true,
            PlayerBackend.fvp => fvpDirectEligible ?? true,
            PlayerBackend.auto => true,
          })
        PlaybackAttempt(backend: backend, route: PlaybackRoute.direct),
    ],
  ];
}

/// Addons already own a guarded proxy. The engine sees the same input for
/// either route, so retrying a second route would duplicate the same request.
List<PlaybackAttempt> guardedPlaybackAttempts(List<PlaybackAttempt> plan) {
  final seen = <PlayerBackend>{};
  return [
    for (final attempt in plan)
      if (seen.add(attempt.backend))
        PlaybackAttempt(backend: attempt.backend, route: PlaybackRoute.direct),
  ];
}
