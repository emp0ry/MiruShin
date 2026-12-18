import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/media_status_formatter.dart';

enum LibrarySort {
  titleAZ('Title A–Z'),
  titleZA('Title Z–A', descending: true),
  scoreHigh('Score ↓', descending: true),
  scoreLow('Score ↑'),
  progressHigh('Progress ↓', descending: true),
  progressLow('Progress ↑'),
  updatedNewest('Updated Newest', descending: true),
  updatedOldest('Updated Oldest'),
  addedNewest('Added Newest', descending: true),
  addedOldest('Added Oldest'),
  repeatHigh('Rewatches ↓', descending: true),
  repeatLow('Rewatches ↑'),
  airingNearest('Airing Next'),
  avgScoreHigh('Avg Score ↓', descending: true),
  avgScoreLow('Avg Score ↑'),
  releaseNewest('Release date', descending: true),
  releaseOldest('Release date'),
  popularityHigh('Popularity', descending: true),
  popularityLow('Popularity');

  const LibrarySort(this.label, {this.descending = false});
  final String label;
  final bool descending;

  bool get profileOnly => switch (this) {
    releaseNewest || releaseOldest || popularityHigh || popularityLow => true,
    _ => false,
  };

  bool get needsEntry => switch (this) {
    scoreHigh ||
    scoreLow ||
    progressHigh ||
    progressLow ||
    updatedNewest ||
    updatedOldest ||
    addedNewest ||
    addedOldest ||
    repeatHigh ||
    repeatLow => true,
    _ => false,
  };

  Comparable<dynamic>? keyFor(LibraryTitle title, DateTime now) {
    final media = title.item;
    final entry = title.entry;
    return switch (this) {
      titleAZ || titleZA => media.title.toLowerCase(),
      scoreHigh || scoreLow => title.score,
      progressHigh || progressLow => entry?.progress,
      updatedNewest || updatedOldest => entry?.updatedAt,
      addedNewest || addedOldest => entry?.createdAt,
      repeatHigh || repeatLow => entry?.repeat,
      airingNearest => title.upcoming(now),
      avgScoreHigh || avgScoreLow =>
        entry?.avgScore ?? (media.rating > 0 ? media.rating * 10 : null),
      releaseNewest || releaseOldest =>
        media.externalIds['anilist_start_date'] ??
            (media.year > 0 ? media.year.toString() : null),
      popularityHigh || popularityLow => int.tryParse(
        media.externalIds['anilist_popularity'] ?? '',
      ),
    };
  }

  // Keep ties in source order and titles with missing data at the end.
  List<LibraryTitle> sorted(Iterable<LibraryTitle> titles) {
    final now = DateTime.now();
    final keyed = [
      for (final (index, title) in titles.indexed)
        (index: index, title: title, key: keyFor(title, now)),
    ];
    keyed.sort((a, b) {
      final left = a.key;
      final right = b.key;
      if (left == null) return right == null ? a.index.compareTo(b.index) : 1;
      if (right == null) return -1;
      final order = left.compareTo(right);
      return order == 0
          ? a.index.compareTo(b.index)
          : descending
          ? -order
          : order;
    });
    return [for (final row in keyed) row.title];
  }
}

enum LibraryFlag {
  airingSoon('Airing soon'),
  behind('Behind'),
  hasNotes('Has notes'),
  repeating('Repeating'),
  unscored('Unscored'),
  unstarted('Not started'),
  finishedProgress('Finished progress');

  const LibraryFlag(this.label);
  final String label;
}

String libraryStatusLabel(AniListListStatus status, {required bool manga}) =>
    switch (status) {
      AniListListStatus.current when manga => 'Reading',
      AniListListStatus.repeating => manga ? 'Rereading' : 'Rewatching',
      _ => status.label,
    };

/// Favourites may exist without an entry in the profile owner's list.
class LibraryTitle {
  const LibraryTitle(this.item, {this.entry, this.favouriteScore});
  LibraryTitle.fromEntry(AniListAnimeListEntry value)
    : this(value.mediaItem, entry: value);

  final MediaItem item;
  final AniListAnimeListEntry? entry;
  final double? favouriteScore;

  double? get score => entry?.score ?? favouriteScore;
  String? get format => entry?.format ?? item.externalIds['anilist_format'];
  String get mediaStatus => humanReadableMediaStatus(item.statusLabel);
  String get source => _anilistSourceValue(item);
  List<String> get tags =>
      anilistTagInfos(item).map((tag) => tag.name).toList();
  bool? get adult => _anilistBoolMetadata(item, 'anilist_is_adult');
  bool? get licensed => _anilistBoolMetadata(item, 'anilist_is_licensed');

  DateTime? upcoming(DateTime now) {
    final schedule = AnimeAiringSchedule.forLibrary(
      item,
      nextEpisode: entry?.nextEpisode,
      airingAt: entry?.airingAt,
      now: now,
    );
    return schedule.isUpcoming(now) ? schedule.airingAt : null;
  }

  bool matchesFlag(LibraryFlag flag) {
    final e = entry;
    return switch (flag) {
      LibraryFlag.airingSoon => upcoming(DateTime.now()) != null,
      LibraryFlag.behind =>
        e != null &&
            animeEpisodesBehind(
                  item,
                  progress: e.progress,
                  nextEpisode: e.nextEpisode,
                  airingAt: e.airingAt,
                ) !=
                null,
      LibraryFlag.hasNotes => e != null && e.notes.trim().isNotEmpty,
      LibraryFlag.repeating =>
        e != null && (e.repeat > 0 || e.status == AniListListStatus.repeating),
      LibraryFlag.unscored => (score ?? 0) <= 0,
      LibraryFlag.unstarted => e != null && e.progress <= 0,
      LibraryFlag.finishedProgress =>
        e != null &&
            (item.episodeCount ?? 0) > 0 &&
            e.progress >= item.episodeCount!,
    };
  }
}

class LibrarySelection<T> {
  LibrarySelection();
  LibrarySelection.copy(LibrarySelection<T> other) {
    included.addAll(other.included);
    excluded.addAll(other.excluded);
  }
  final Set<T> included = {};
  final Set<T> excluded = {};
  int get count => included.length + excluded.length;
  bool accepts(T? value) =>
      (included.isEmpty || included.contains(value)) &&
      !excluded.contains(value);
  bool acceptsAny(Iterable<T> values) =>
      (included.isEmpty || values.any(included.contains)) &&
      (excluded.isEmpty || !values.any(excluded.contains));
}

class LibraryFilters {
  LibraryFilters();
  LibraryFilters.copy(LibraryFilters other) {
    statuses = LibrarySelection.copy(other.statuses);
    mediaStatuses = LibrarySelection.copy(other.mediaStatuses);
    genres = LibrarySelection.copy(other.genres);
    formats = LibrarySelection.copy(other.formats);
    sources = LibrarySelection.copy(other.sources);
    tags = LibrarySelection.copy(other.tags);
    flags = LibrarySelection.copy(other.flags);
    years = LibrarySelection.copy(other.years);
    countries = LibrarySelection.copy(other.countries);
    adultFilter = other.adultFilter;
    licensedFilter = other.licensedFilter;
    minScore = other.minScore;
    minRating = other.minRating;
  }

  var statuses = LibrarySelection<AniListListStatus>();
  var mediaStatuses = LibrarySelection<String>();
  var genres = LibrarySelection<String>();
  var formats = LibrarySelection<String>();
  var sources = LibrarySelection<String>();
  var tags = LibrarySelection<String>();
  var flags = LibrarySelection<LibraryFlag>();
  var years = LibrarySelection<int>();
  var countries = LibrarySelection<String>();
  bool? adultFilter;
  bool? licensedFilter;
  double minScore = 0;
  double minRating = 0;

  bool get needsEntry =>
      statuses.count > 0 ||
      minScore > 0 ||
      flags.included
          .followedBy(flags.excluded)
          .any((flag) => flag != LibraryFlag.airingSoon);

  int get count =>
      statuses.count +
      mediaStatuses.count +
      genres.count +
      formats.count +
      sources.count +
      tags.count +
      flags.count +
      years.count +
      countries.count +
      (minScore > 0 ? 1 : 0) +
      (minRating > 0 ? 1 : 0) +
      (adultFilter == null ? 0 : 1) +
      (licensedFilter == null ? 0 : 1);

  bool accepts(LibraryTitle title) {
    final media = title.item;
    return statuses.accepts(title.entry?.status) &&
        (mediaStatuses.count == 0 ||
            mediaStatuses.accepts(title.mediaStatus)) &&
        genres.acceptsAny(media.genres) &&
        formats.accepts(title.format) &&
        (sources.count == 0 || sources.accepts(title.source)) &&
        years.accepts(media.year) &&
        countries.accepts(media.externalIds['anilist_country']) &&
        (adultFilter == null || (title.adult == true) == adultFilter) &&
        (licensedFilter == null ||
            (title.licensed == true) == licensedFilter) &&
        (title.score ?? 0) >= minScore &&
        media.rating >= minRating &&
        flags.included.every(title.matchesFlag) &&
        !flags.excluded.any(title.matchesFlag) &&
        (tags.count == 0 || tags.acceptsAny(title.tags));
  }
}

const List<AniListListStatus> libraryStatusOrder = <AniListListStatus>[
  AniListListStatus.current,
  AniListListStatus.planning,
  AniListListStatus.completed,
  AniListListStatus.paused,
  AniListListStatus.dropped,
  AniListListStatus.repeating,
];

String _anilistSourceValue(MediaItem item) {
  return (item.externalIds['anilist_source'] ??
          item.externalIds['mal_source'] ??
          '')
      .trim();
}

String humanizeAniListSource(String raw) {
  final String normalized = raw.trim().toUpperCase();
  return switch (normalized) {
    'TV' => 'TV',
    'ONA' => 'ONA',
    'OVA' => 'OVA',
    'MANGA' => 'Manga',
    'LIGHT_NOVEL' => 'Light Novel',
    'WEB_NOVEL' => 'Web Novel',
    'VISUAL_NOVEL' => 'Visual Novel',
    'VIDEO_GAME' => 'Video Game',
    'LIVE_ACTION' => 'Live Action',
    'MULTIMEDIA_PROJECT' => 'Multimedia Project',
    'PICTURE_BOOK' => 'Picture Book',
    _ =>
      normalized
          .split('_')
          .where((String part) => part.isNotEmpty)
          .map((String part) => '${part[0]}${part.substring(1).toLowerCase()}')
          .join(' '),
  };
}

List<({String category, String name})> anilistTagInfos(MediaItem item) {
  final String? raw = item.externalIds['anilist_tags'];
  if (raw == null || raw.trim().isEmpty) {
    return const <({String category, String name})>[];
  }
  final Map<String, String> byName = <String, String>{};
  for (final String entry in raw.split('|')) {
    final ({String category, String name})? tag = _anilistTagInfoFromCache(
      entry,
    );
    if (tag == null || tag.name.isEmpty) continue;
    byName.putIfAbsent(tag.name, () => tag.category);
  }
  return byName.entries
      .map(
        (MapEntry<String, String> entry) =>
            (name: entry.key, category: entry.value),
      )
      .toList()
    ..sort(compareAniListTags);
}

({String category, String name})? _anilistTagInfoFromCache(String entry) {
  final List<String> parts = entry.split(':');
  if (parts.length >= 5 &&
      int.tryParse(parts[parts.length - 4]) != null &&
      _isBit(parts[parts.length - 3]) &&
      _isBit(parts[parts.length - 2])) {
    final String name = parts.sublist(0, parts.length - 4).join(':').trim();
    final String category = parts.last.trim();
    return (name: name, category: category.isEmpty ? 'Other' : category);
  }
  if (parts.length >= 4 &&
      int.tryParse(parts[parts.length - 3]) != null &&
      _isBit(parts[parts.length - 2]) &&
      _isBit(parts[parts.length - 1])) {
    final String name = parts.sublist(0, parts.length - 3).join(':').trim();
    return (name: name, category: 'Other');
  }
  final String fallback = entry.trim();
  return fallback.isEmpty ? null : (name: fallback, category: 'Other');
}

bool _isBit(String value) => value == '0' || value == '1';

int compareAniListTags(
  ({String category, String name}) a,
  ({String category, String name}) b,
) {
  final int category = compareAniListTagCategories(a.category, b.category);
  if (category != 0) return category;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

const Set<String> _aniListTagCategoryPrefixes = <String>{
  'Cast',
  'Demographic',
  'Setting',
  'Sexual Content',
  'Technical',
  'Theme',
};

const List<String> _aniListTagCategoryLeaves = <String>[
  'Card & Board Game',
  'Sexual Content',
  'Slice of Life',
  'Main Cast',
  'Organisations',
  'Organizations',
  'Technical',
  'Demographic',
  'Universe',
  'Vehicle',
  'Fantasy',
  'Romance',
  'Comedy',
  'Action',
  'Drama',
  'Scene',
  'Traits',
  'Sci-Fi',
  'Mecha',
  'Other',
  'Sport',
  'Music',
  'Arts',
  'Game',
  'Time',
  'Cast',
  'Theme',
];

int compareAniListTagCategories(String a, String b) {
  final String displayA = displayAniListTagCategory(a);
  final String displayB = displayAniListTagCategory(b);
  final bool otherA = displayA.toLowerCase() == 'other';
  final bool otherB = displayB.toLowerCase() == 'other';
  if (otherA != otherB) return otherA ? 1 : -1;
  return displayA.toLowerCase().compareTo(displayB.toLowerCase());
}

String displayAniListTagCategory(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return 'Other';
  for (final String leaf in _aniListTagCategoryLeaves) {
    if (trimmed == leaf || trimmed.endsWith('-$leaf')) return leaf;
  }
  final int dash = trimmed.indexOf('-');
  if (dash <= 0) return trimmed;
  final String prefix = trimmed.substring(0, dash).trim();
  final String suffix = trimmed.substring(dash + 1).trim();
  if (_aniListTagCategoryPrefixes.contains(prefix) && suffix.isNotEmpty) {
    return suffix;
  }
  return trimmed;
}

bool? _anilistBoolMetadata(MediaItem item, String key) {
  final String? value = item.externalIds[key]?.trim().toLowerCase();
  if (value == 'true') return true;
  if (value == 'false') return false;
  if (key == 'anilist_is_adult') {
    return switch (item.externalIds['mal_nsfw']?.trim().toLowerCase()) {
      'gray' || 'black' => true,
      'white' => false,
      _ => null,
    };
  }
  return null;
}
