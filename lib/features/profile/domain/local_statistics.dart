import '../../../shared/models/anilist_models.dart';
import '../../library/domain/canonical_library_models.dart';
import 'anilist_profile_models.dart';

/// Statistics for a library kept on this device, in the shape the profile
/// widgets already use. The mean score keeps the library's 0–10 scale.
AniListUserStatistics localLibraryStatistics(
  Iterable<AniListAnimeListEntry> entries, {
  required bool manga,
}) {
  final genres = <String, int>{};
  int count = 0;
  int progress = 0;
  int volumes = 0;
  int minutes = 0;
  int scored = 0;
  double score = 0;
  for (final entry in entries) {
    final item = entry.mediaItem;
    final done = entry.progress + entry.repeat * (item.episodeCount ?? 0);
    count++;
    progress += done;
    volumes += entry.progressVolumes;
    if (!manga) minutes += done * (item.runtimeMinutes ?? 0);
    if (entry.score case final double value when value > 0) {
      score += value;
      scored++;
    }
    for (final genre in item.genres) {
      genres[genre] = (genres[genre] ?? 0) + 1;
    }
  }
  final top = genres.entries.toList()
    ..sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      return byCount != 0 ? byCount : a.key.compareTo(b.key);
    });
  return AniListUserStatistics(
    count: count,
    meanScore: scored == 0 ? 0 : score / scored,
    minutesWatched: minutes,
    episodesWatched: manga ? 0 : progress,
    chaptersRead: manga ? progress : 0,
    volumesRead: volumes,
    genres: [
      for (final genre in top)
        AniListStatisticValue(label: genre.key, count: genre.value),
    ],
  );
}

/// Daily activity made on this device or in the player. Imports and sync
/// arrive in bulk and would hide what the person actually did.
List<AniListActivityDay> localActivityDays(
  Iterable<LibraryActivityEvent> events,
) {
  final days = <DateTime, int>{};
  for (final event in events) {
    if (event.originKind != LibraryOriginKind.user &&
        event.originKind != LibraryOriginKind.player) {
      continue;
    }
    final time = event.occurredAt.toLocal();
    final day = DateTime(time.year, time.month, time.day);
    days[day] = (days[day] ?? 0) + 1;
  }
  return [
    for (final MapEntry(key: day, value: count) in days.entries)
      (
        date: day.millisecondsSinceEpoch ~/ 1000,
        count: count,
        level: count.clamp(1, 5),
      ),
  ];
}
