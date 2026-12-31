import '../../core/content/content_safety_policy.dart';
import '../../shared/models/anilist_models.dart';
import '../../shared/models/media_item.dart';

enum AiringNotificationScope {
  all('all', 'All'),
  watchingAndRewatching('watchingAndRewatching', 'Watching/Rewatching');

  const AiringNotificationScope(this.cacheValue, this.labelKey);

  final String cacheValue;
  final String labelKey;

  static AiringNotificationScope fromCacheValue(Object? value) {
    final String raw = value?.toString() ?? '';
    return AiringNotificationScope.values.firstWhere(
      (AiringNotificationScope scope) =>
          scope.cacheValue == raw || scope.name == raw,
      orElse: () => AiringNotificationScope.all,
    );
  }

  bool includesStatus(AniListListStatus status) {
    return switch (this) {
      AiringNotificationScope.all =>
        status == AniListListStatus.current ||
            status == AniListListStatus.planning ||
            status == AniListListStatus.repeating,
      AiringNotificationScope.watchingAndRewatching =>
        status == AniListListStatus.current ||
            status == AniListListStatus.repeating,
    };
  }
}

// Notifications may outlive the account, session and age signal. Keep
// opt-in metadata and artwork off the lock screen.
const _airingPolicy = ContentSafetyPolicy(showMature: false);

// Only AniList's public anime covers may be requested for a reminder. Keep
// this restriction in sync with the worker, which also reads older schedules.
final _animeCover = RegExp(
  r'^https://s[34]\.anilist\.co/file/anilistcdn/media/anime/cover/(?:large|medium|small)/[\w-]+\.(?:jpe?g|png|webp)$',
  caseSensitive: false,
);

String? airingPosterUrl(MediaItem media) {
  if (!_animeCover.hasMatch(media.posterUrl) ||
      _airingPolicy.artworkFor(media) != ArtworkVisibility.normal) {
    return null;
  }
  return media.posterUrl;
}

List<AniListAnimeListEntry> upcomingAirings(
  List<AniListAnimeListFolder> folders,
  DateTime now,
  AiringNotificationScope scope,
) {
  return folders
      .expand((folder) => folder.entries)
      .where(
        (entry) =>
            entry.nextEpisode != null &&
            (entry.airingAt?.isAfter(now) ?? false) &&
            scope.includesStatus(entry.status) &&
            _airingPolicy.allowsRecommendation(entry.mediaItem),
      )
      .toList()
    ..sort((a, b) => a.airingAt!.compareTo(b.airingAt!));
}
