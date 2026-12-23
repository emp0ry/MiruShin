import 'media_item.dart';

const anilistAiringKnownKey = 'anilist_airing_known';
const shikimoriAiringKnownKey = 'shikimori_airing_known';
const shikimoriEpisodesAiredKey = 'shikimori_episodes_aired';
const shikimoriNextEpisodeAtKey = 'shikimori_next_episode_at';

String _releaseStatus(MediaItem media) =>
    media.statusLabel.trim().toUpperCase().replaceAll(' ', '_');

bool _hasEndedBroadcast(MediaItem media) => switch (_releaseStatus(media)) {
  'FINISHED' ||
  'FINISHED_AIRING' ||
  'RELEASED' ||
  'CANCELLED' ||
  'CANCELED' => true,
  _ => false,
};

bool _isCurrentlyBroadcasting(MediaItem media) =>
    switch (_releaseStatus(media)) {
      'RELEASING' || 'CURRENTLY_AIRING' || 'ONGOING' || 'AIRING' => true,
      _ => false,
    };

/// An episode/time pair belongs to one snapshot. Never combine a cached
/// episode number with a newer timestamp or extrapolate a weekly schedule.
class AnimeAiringSchedule {
  const AnimeAiringSchedule({this.nextEpisode, this.airingAt});

  final int? nextEpisode;
  final DateTime? airingAt;

  factory AnimeAiringSchedule.fromMedia(
    MediaItem media, {
    int? legacyNextEpisode,
    DateTime? legacyAiringAt,
  }) {
    final ids = media.externalIds;
    final episode = int.tryParse(ids[anilistNextAiringEpisodeKey] ?? '');
    final seconds = int.tryParse(ids[anilistNextAiringAtKey] ?? '');
    final cached = AnimeAiringSchedule(
      nextEpisode: episode != null && episode > 0 ? episode : null,
      airingAt: seconds != null && seconds > 0
          ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true)
          : null,
    );
    // New snapshots explicitly distinguish "no next airing" from a provider
    // that did not return this field. This also clears a finished title.
    if (ids[anilistAiringKnownKey] == 'true') return cached;
    final legacy = AnimeAiringSchedule(
      nextEpisode: legacyNextEpisode,
      airingAt: legacyAiringAt,
    );
    if (cached.nextEpisode == null) return legacy;
    if (legacy.nextEpisode == null) return cached;
    if (cached.airingAt != null &&
        (legacy.airingAt == null ||
            cached.airingAt!.isAfter(legacy.airingAt!))) {
      return cached;
    }
    return legacy;
  }

  static AnimeAiringSchedule forLibrary(
    MediaItem media, {
    int? nextEpisode,
    DateTime? airingAt,
    DateTime? now,
  }) {
    // A completed broadcast overrides stale schedules from either provider.
    // Keep the stored metadata intact; only its Library presentation changes.
    if (media.type != MediaType.anime || _hasEndedBroadcast(media)) {
      return const AnimeAiringSchedule();
    }
    final at = now ?? DateTime.now();
    final anilist = AnimeAiringSchedule.fromMedia(
      media,
      legacyNextEpisode: nextEpisode,
      legacyAiringAt: airingAt,
    );
    if (anilist.isUpcoming(at)) return anilist;
    final aired = int.tryParse(
      media.externalIds[shikimoriEpisodesAiredKey] ?? '',
    );
    final shikiAt = DateTime.tryParse(
      media.externalIds[shikimoriNextEpisodeAtKey] ?? '',
    );
    if (aired != null && aired >= 0 && shikiAt != null && shikiAt.isAfter(at)) {
      return AnimeAiringSchedule(nextEpisode: aired + 1, airingAt: shikiAt);
    }
    return anilist;
  }

  bool isUpcoming(DateTime now) =>
      nextEpisode != null &&
      nextEpisode! > 0 &&
      airingAt != null &&
      airingAt!.isAfter(now);

  int? airedEpisodes(DateTime now) {
    final episode = nextEpisode;
    if (episode == null || episode <= 0) return null;
    // An expired next-airing row proves that ONE further episode aired. It
    // does not prove any subsequent episodes aired during an API outage.
    return airingAt != null && !airingAt!.isAfter(now) ? episode : episode - 1;
  }
}

Map<String, String> mergeAiringMetadata(
  Map<String, String> cached,
  Map<String, String> incoming,
) {
  final result = {...cached};
  if (incoming[anilistAiringKnownKey] == 'true') {
    result.remove(anilistNextAiringEpisodeKey);
    result.remove(anilistNextAiringAtKey);
  }
  if (incoming[shikimoriAiringKnownKey] == 'true') {
    result.remove(shikimoriEpisodesAiredKey);
    result.remove(shikimoriNextEpisodeAtKey);
  }
  return result..addAll(incoming);
}

/// A known count of zero differs from an unknown schedule. The season total
/// includes future episodes and cannot tell us how many are available today.
({int aired, DateTime? nextAiringAt})? ongoingAnimeAvailability(
  MediaItem media, {
  required DateTime now,
  int? nextEpisode,
  DateTime? airingAt,
}) {
  if (media.type != MediaType.anime || !_isCurrentlyBroadcasting(media)) {
    return null;
  }
  final schedule = AnimeAiringSchedule.forLibrary(
    media,
    nextEpisode: nextEpisode,
    airingAt: airingAt,
    now: now,
  );
  var aired = schedule.airedEpisodes(now);
  if (schedule.isUpcoming(now)) {
    return (aired: aired!, nextAiringAt: schedule.airingAt);
  }
  final shikiAired = int.tryParse(
    media.externalIds[shikimoriEpisodesAiredKey] ?? '',
  );
  if (shikiAired != null && shikiAired >= 0) {
    // A Shikimori snapshot reports the count before its scheduled episode.
    final next = DateTime.tryParse(
      media.externalIds[shikimoriNextEpisodeAtKey] ?? '',
    );
    final count = next != null && !next.isAfter(now)
        ? shikiAired + 1
        : shikiAired;
    if (aired == null || count > aired) aired = count;
  }
  return aired == null ? null : (aired: aired, nextAiringAt: null);
}

int? animeEpisodesBehind(
  MediaItem media, {
  required int progress,
  int? nextEpisode,
  DateTime? airingAt,
  DateTime? now,
}) {
  final aired = ongoingAnimeAvailability(
    media,
    nextEpisode: nextEpisode,
    airingAt: airingAt,
    now: now ?? DateTime.now(),
  )?.aired;
  if (aired == null) return null;
  final behind = aired - (progress < 0 ? 0 : progress);
  return behind > 0 ? behind : null;
}
