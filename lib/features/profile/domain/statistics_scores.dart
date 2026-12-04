import 'anilist_profile_models.dart';

/// AniList aggregates use a 100-point average. Histogram bucket values follow
/// the list format for whole-point scores, while decimal scores come as
/// normalized integers, usually rounded into five-point buckets.
class StatisticsScores {
  StatisticsScores.fromAniList(
    List<AniListStatisticValue> values,
    String? accountFormat,
  ) {
    final entries = <({num score, AniListStatisticValue source})>[
      for (final value in values)
        if (value.count > 0)
          if (_score(value) case final score?) (score: score, source: value),
    ]..sort((a, b) => a.score.compareTo(b.score));

    final accountScale = switch (accountFormat?.trim().toUpperCase()) {
      'POINT_3' || 'SMILEY' => 3,
      'POINT_5' => 5,
      'POINT_10' || 'POINT_10_DECIMAL' => 10,
      'POINT_100' => 100,
      _ => null,
    };
    final decimal = accountFormat?.trim().toUpperCase() == 'POINT_10_DECIMAL';
    final normalized =
        accountScale != null &&
        accountScale != 100 &&
        entries.any((entry) => entry.score > accountScale);
    scale = decimal
        ? 10
        : normalized
        ? 100
        : accountScale;
    buckets = [
      for (final entry in entries)
        (
          score: decimal ? entry.score / 10 : entry.score,
          count: entry.source.count,
        ),
    ];
  }

  late final int? scale;
  late final List<({num score, int count})> buckets;

  static num? _score(AniListStatisticValue value) {
    final score =
        num.tryParse(value.label) ?? (value.value > 0 ? value.value : null);
    // A zero or missing score means that the title has not been rated.
    return score != null && score.isFinite && score > 0 && score <= 100
        ? score
        : null;
  }
}
