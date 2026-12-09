import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../addons/application/universal_addons.dart';
import '../../addons/data/addon_transport.dart';
import '../../addons/protocol/addon_protocol.dart';
import '../../addons/protocol/addon_urls.dart';
import '../../addons/protocol/media_identity.dart';
import '../../metadata/data/anilist_anime_client.dart';
import '../../metadata/data/anira_client.dart';
import '../../metadata/domain/anira_models.dart';
import '../data/aniskip_client.dart';
import '../domain/player_models.dart';
import '../domain/video_segments.dart';
import 'playback_controller.dart';
import 'player_settings.dart';

final _aniSkipForPlayerProvider = Provider<AniSkipClient>(
  (Ref ref) => AniSkipClient(),
);
final _aniListForSkipProvider = Provider<AniListAnimeClient>(
  (Ref ref) => AniListAnimeClient(),
);
final _aniraForPlayerProvider = Provider<AniraClient>(
  (Ref ref) => AniraClient(),
);

final _skipMarkerRequestProvider = Provider.autoDispose<_SkipMarkerRequest>((
  ref,
) {
  final request = ref.watch(
    playbackControllerProvider.select(
      (state) => (
        state.item,
        state.server,
        state.quality,
        state.engine,
        state.loading,
      ),
    ),
  );
  final (item, server, quality, engine, loading) = request;
  _SkipMarkerRequest read() {
    final bool ready = !loading && engine?.value.isInitialized == true;
    return _SkipMarkerRequest(
      item,
      server,
      quality,
      ready ? engine!.value.duration : Duration.zero,
      ready ? engine!.embeddedSegments : const [],
    );
  }

  var current = read();
  if (engine != null) {
    void onEngineChanged() {
      final next = read();
      if (next == current) return;
      current = next;
      ref.invalidateSelf();
    }

    engine.state.addListener(onEngineChanged);
    ref.onDispose(() => engine.state.removeListener(onEngineChanged));
  }
  return current;
});

final skipMarkersProvider = FutureProvider.autoDispose<SkipMarkers>((
  Ref ref,
) async {
  final _SkipMarkerRequest request = ref.watch(_skipMarkerRequestProvider);
  final MediaPlaybackItem? item = request.item;
  if (item == null) return const SkipMarkers();
  final PlayerSettings settings =
      ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
  final AddonProtocol protocol = ref.watch(addonProtocolProvider);
  final AddonCancellation cancellation = AddonCancellation();
  ref.onDispose(cancellation.cancel);
  final AniSkipClient aniskip = ref.watch(_aniSkipForPlayerProvider);
  final AniListAnimeClient anilist = ref.watch(_aniListForSkipProvider);
  final AniraClient anira = ref.watch(_aniraForPlayerProvider);
  const SegmentResolver resolver = SegmentResolver();
  final StreamTiming? timing = request.server?.timing;
  if (request.duration <= Duration.zero) return const SkipMarkers();

  final List<VideoSegment> embedded = request.embedded;
  if (timing != null) {
    final List<NetworkAddon> addons =
        ref.watch(universalAddonsProvider).value ?? const [];
    final List<VideoSegment> manual = await ref.watch(
      manualVideoSegmentsProvider(request.server!.id).future,
    );
    final List<VideoSegment> direct =
        timing.duration == null ||
            resolver.sameDuration(timing.duration!, request.duration)
        ? timing.segments
        : const [];
    final List<NetworkAddon> providers = addons
        .where(
          (NetworkAddon addon) =>
              addon.enabled &&
              addon.capabilities?.versions['timing'] == 1 &&
              AddonContentPolicy.current.allows([addon.rating]),
        )
        .take(8)
        .toList();
    final results = timing.releaseId.isEmpty
        ? const <List<VideoSegment>>[]
        : await Future.wait([
            for (final NetworkAddon addon in providers)
              _loadIndependentSegments(
                AddonLibrary(protocol, addon, cancellation),
                timing,
                request.duration,
              ),
          ]);
    return SkipMarkers.fromSegments(
      resolver.resolve(
        duration: request.duration,
        sources: [manual, direct, embedded, ...results],
      ),
    );
  }

  final List<VideoSegment> direct = item.skipMarkers.segments;
  List<VideoSegment> remote = const [];
  final double episode = item.episodeNumber;
  if (settings.useAniSkip &&
      !item.externalIds.containsKey('mirushin_offline_download_id') &&
      episode.isFinite &&
      episode > 0 &&
      episode == episode.truncateToDouble() &&
      (settings.skipMarkersSource == SkipMarkersSource.mirushin ||
          !item.skipMarkers.hasOpening ||
          !item.skipMarkers.hasEnding)) {
    final MediaIdentity identity = MediaIdentity(
      item.externalIds,
      scope: '',
      id: item.id,
    );
    final String? aniId =
        identity.providerId('anilist') ??
        (item.id.startsWith('anilist:') ? item.id.split(':').last : null);
    final int? malId =
        int.tryParse(identity.providerId('mal') ?? '') ??
        await _lookupMal(anilist, int.tryParse(aniId ?? ''));
    if (malId != null && !cancellation.isCancelled) {
      final SkipMarkers ani = await aniskip.getSkipMarkers(
        malId: malId,
        episode: episode.toInt(),
        episodeLength: request.duration,
      );
      remote = ani.segments;
      // The original Anira fallback is scoped to legacy anime with a trusted
      // metadata runtime. Anira itself does not identify a particular release.
      final int? minutes = int.tryParse(
        item.externalIds['runtime_minutes'] ?? '',
      );
      if ((!ani.hasOpening || !ani.hasEnding) &&
          minutes != null &&
          (Duration(minutes: minutes) - request.duration).abs() <
              const Duration(seconds: 30)) {
        final AniraEpisodeTimeskips? times = await anira.getEpisodeTimeskips(
          malId.toString(),
          episode.toInt(),
        );
        if (times != null) {
          remote = [...remote, ..._legacyAniraSegments(times, ani)];
        }
      }
    }
  }
  return SkipMarkers.fromSegments(
    resolver.resolve(
      duration: request.duration,
      sources: [
        embedded,
        if (settings.skipMarkersSource == SkipMarkersSource.mirushin) remote,
        direct,
        if (settings.skipMarkersSource == SkipMarkersSource.addon) remote,
      ],
    ),
  );
});

final manualVideoSegmentsProvider = FutureProvider.autoDispose
    .family<List<VideoSegment>, String>((Ref ref, String serverId) async {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final List<String> data =
          prefs.getStringList('addonSegments.v1.$serverId') ?? const [];
      return [
        for (int index = 0; index + 2 < data.length; index += 3)
          if (VideoSegment.fromJson({
                'type': data[index],
                'startMs': int.tryParse(data[index + 1]),
                'endMs': int.tryParse(data[index + 2]),
              })
              case final VideoSegment segment)
            segment,
      ];
    });

Future<void> saveManualVideoSegments(
  String serverId,
  List<VideoSegment> segments,
) async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  final bool saved = await prefs.setStringList('addonSegments.v1.$serverId', [
    for (final VideoSegment segment in segments) ...[
      segment.type,
      '${segment.start.inMilliseconds}',
      '${segment.end.inMilliseconds}',
    ],
  ]);
  if (!saved) throw StateError('Could not save the video segments.');
}

Future<List<VideoSegment>> _loadIndependentSegments(
  AddonLibrary library,
  StreamTiming timing,
  Duration measured,
) async {
  try {
    final AddonJson result = await library.resource(
      'segments',
      timing.mediaType,
      timing.videoId,
      extended: true,
      extras: {
        'release': timing.releaseId,
        'durationMs': '${measured.inMilliseconds}',
      },
    );
    final Object? duration = result['durationMs'];
    if (result['videoId'] != timing.videoId ||
        result['releaseId'] != timing.releaseId ||
        duration is! int ||
        duration <= 0 ||
        duration > const Duration(hours: 48).inMilliseconds ||
        !const SegmentResolver().sameDuration(
          Duration(milliseconds: duration),
          measured,
        )) {
      return const [];
    }
    return addonObjects(
      result['segments'],
    ).map(VideoSegment.fromJson).whereType<VideoSegment>().toList();
  } on AddonException {
    return const [];
  }
}

Future<int?> _lookupMal(AniListAnimeClient anilist, int? id) async {
  if (id == null) return null;
  try {
    return (await anilist.getById(id))?.malId;
  } on Object {
    return null;
  }
}

List<VideoSegment> _legacyAniraSegments(
  AniraEpisodeTimeskips times,
  SkipMarkers primary,
) {
  VideoSegment? segment(String type, double? start, double? end) {
    if (start == null || end == null || !start.isFinite || !end.isFinite) {
      return null;
    }
    return VideoSegment(
      type,
      Duration(milliseconds: (start * 1000).round()),
      Duration(milliseconds: (end * 1000).round()),
    );
  }

  return [
    if (!primary.hasOpening)
      ?segment('opening', times.openingStart, times.openingEnd),
    if (!primary.hasEnding)
      ?segment('ending', times.endingStart, times.endingEnd),
  ];
}

class _SkipMarkerRequest {
  const _SkipMarkerRequest(
    this.item,
    this.server,
    this.quality,
    this.duration,
    this.embedded,
  );

  final MediaPlaybackItem? item;
  final MediaServer? server;
  final StreamQuality? quality;
  final Duration duration;
  final List<VideoSegment> embedded;

  @override
  bool operator ==(Object other) =>
      other is _SkipMarkerRequest &&
      identical(item, other.item) &&
      identical(server, other.server) &&
      identical(quality, other.quality) &&
      duration.inSeconds == other.duration.inSeconds &&
      embedded.length == other.embedded.length &&
      embedded.indexed.every((entry) => entry.$2 == other.embedded[entry.$1]);

  @override
  int get hashCode => Object.hash(
    item,
    server,
    quality,
    duration.inSeconds,
    Object.hashAll(embedded),
  );
}
