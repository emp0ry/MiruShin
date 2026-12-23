import '../domain/normalized_models.dart';

double watchWatchedEpisodeThrough({
  required int trackerProgress,
  required Map<(int, double), EpisodeProgress> checkpoints,
  required int season,
  Iterable<double> sourceWatched = const [],
}) {
  double watchedThrough = trackerProgress.toDouble();
  for (final entry in checkpoints.entries) {
    final (checkpointSeason, number) = entry.key;
    if (checkpointSeason == season &&
        number >= 1 &&
        number > watchedThrough &&
        entry.value.isWatched) {
      watchedThrough = number;
    }
  }
  for (final number in sourceWatched) {
    if (number >= 1 && number > watchedThrough) watchedThrough = number;
  }
  return watchedThrough;
}

double? watchContinueEpisode(double watchedThrough, Iterable<double> episodes) {
  final previous = watchedThrough.floor();
  if (previous < 1) return null;
  return episodes
      .where(
        (number) => number > watchedThrough && number.round() == previous + 1,
      )
      .firstOrNull;
}

typedef EpisodeResume = ({double number, EpisodeProgress? progress});

/// The episode to go on with in one season: the unfinished one, otherwise the
/// next one. Null when there is nothing left to watch.
///
/// [last] is the episode opened last on this device, if it is known. It only
/// matters for a rewatch, where every episode already counts as watched.
/// [available] is the number of episodes that have aired.
EpisodeResume? resumeEpisode({
  required Map<(int, double), EpisodeProgress> checkpoints,
  required int trackerProgress,
  int season = 1,
  double? last,
  int? available,
}) {
  EpisodeProgress? stoppedAt(double number) {
    final progress = checkpoints[(season, number)];
    return progress != null &&
            progress.positionSeconds > 0 &&
            progress.fraction < 0.85
        ? progress
        : null;
  }

  // Specials and single files have no number to count from.
  if (last != null && last <= 0) {
    final progress = stoppedAt(last);
    return progress == null ? null : (number: last, progress: progress);
  }

  final through = watchWatchedEpisodeThrough(
    trackerProgress: trackerProgress,
    checkpoints: checkpoints,
    season: season,
  );
  EpisodeResume? started;
  for (final MapEntry(key: (group, number), value: progress)
      in checkpoints.entries) {
    if (group == season &&
        number > through &&
        stoppedAt(number) != null &&
        (started == null ||
            progress.updatedAt.isAfter(started.progress!.updatedAt))) {
      started = (number: number, progress: progress);
    }
  }
  if (started != null) return started;

  final next = through.floorToDouble() + 1;
  if (available == null || next <= available) {
    return (number: next, progress: null);
  }
  if (last == null || last > through) return null;
  if (stoppedAt(last) case final progress?) {
    return (number: last, progress: progress);
  }
  // Another device may have watched further. Only a later visit to an earlier
  // episode means that the title is being watched again.
  final rewatched = checkpoints[(season, last)]?.updatedAt;
  final finished = checkpoints[(season, through)]?.updatedAt;
  return last < through &&
          rewatched != null &&
          finished != null &&
          rewatched.isAfter(finished)
      ? (number: last.floorToDouble() + 1, progress: null)
      : null;
}
