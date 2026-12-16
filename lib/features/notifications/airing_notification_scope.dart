import '../../core/content/content_safety_policy.dart';
import '../../shared/models/anilist_models.dart';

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

/// Notifications may outlive the account, session and age signal. Keep
/// opt-in metadata off the lock screen on every platform.
List<AniListAnimeListEntry> upcomingAirings(
  List<AniListAnimeListFolder> folders,
  DateTime now,
  AiringNotificationScope scope,
) {
  final cutoff = now.add(const Duration(minutes: 1));
  const policy = ContentSafetyPolicy(showMature: false);
  return folders
      .expand((folder) => folder.entries)
      .where(
        (entry) =>
            entry.nextEpisode != null &&
            (entry.airingAt?.isAfter(cutoff) ?? false) &&
            scope.includesStatus(entry.status) &&
            policy.allowsRecommendation(entry.mediaItem),
      )
      .toList()
    ..sort((a, b) => a.airingAt!.compareTo(b.airingAt!));
}
