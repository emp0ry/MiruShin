import '../../downloads/domain/download_identity.dart';
import '../../downloads/domain/download_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../../watch/domain/stream_identity.dart';
import '../domain/watch_party_models.dart';

class WatchPartyDownloadMatch {
  const WatchPartyDownloadMatch({
    required this.episode,
    required this.isLegacyFallback,
  });

  final DownloadedEpisode episode;
  final bool isLegacyFallback;
}

WatchPartyDownloadMatch? selectWatchPartyDownload({
  required SourceDescriptor descriptor,
  required Iterable<DownloadedEpisode> downloads,
  required bool Function(DownloadedEpisode episode) isPlayable,
}) {
  final List<DownloadedEpisode> exact = <DownloadedEpisode>[];
  final List<DownloadedEpisode> legacy = <DownloadedEpisode>[];

  for (final DownloadedEpisode episode in downloads) {
    if (!episode.isComplete || !isPlayable(episode)) continue;
    if (!_sameMedia(episode, descriptor) ||
        episode.addonId != descriptor.legacyJsAddonId ||
        episode.seasonNumber != descriptor.seasonNumber ||
        episode.episodeNumber != descriptor.episodeNumber) {
      continue;
    }

    if (descriptor.streamKey case final key?) {
      final pref = episode.streamPreference;
      if (pref.serverTitle.isNotEmpty &&
          streamIdentity(pref.serverTitle, pref.voiceoverId) == key) {
        exact.add(episode);
      }
      continue;
    }
    final bool precise = hasPreciseDownloadStreamIdentity(
      episode.streamPreference,
    );
    if (precise) {
      // Some addons embed device-specific or short-lived stream URLs in the
      // episode href. The media/addon/episode plus persisted server/voiceover
      // identity is authoritative; requiring identical hrefs would reject the
      // same downloaded stream on another watch-party device.
      if (downloadPreferenceMatchesStream(
        episode.streamPreference,
        serverId: descriptor.serverId,
        voiceoverId: descriptor.voiceoverId,
      )) {
        exact.add(episode);
      }
    } else {
      // Very old records did not persist server/voiceover. They remain usable
      // only as the last-resort episode-level fallback requested by the user.
      legacy.add(episode);
    }
  }

  int newestFirst(DownloadedEpisode left, DownloadedEpisode right) =>
      right.updatedAt.compareTo(left.updatedAt);
  exact.sort(newestFirst);
  legacy.sort(newestFirst);
  if (exact.isNotEmpty) {
    return WatchPartyDownloadMatch(
      episode: exact.first,
      isLegacyFallback: false,
    );
  }
  if (legacy.isNotEmpty) {
    return WatchPartyDownloadMatch(
      episode: legacy.first,
      isLegacyFallback: true,
    );
  }
  return null;
}

bool _sameMedia(DownloadedEpisode episode, SourceDescriptor descriptor) {
  if (episode.mediaId == descriptor.mediaId) return true;
  final MediaIdentity downloadedIdentity = MediaIdentity.fromExternalIds(
    episode.media.externalIds,
    mediaId: episode.mediaId,
  );
  final MediaIdentity hostIdentity = MediaIdentity.fromExternalIds(
    descriptor.externalIds,
    mediaId: descriptor.mediaId,
  );
  return downloadedIdentity.hasProviderId &&
      hostIdentity.hasProviderId &&
      downloadedIdentity.matches(hostIdentity);
}
