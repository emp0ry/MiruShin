import 'addon_urls.dart';

class MediaIdentity {
  MediaIdentity(
    Map<String, String> ids, {
    required this.scope,
    required this.id,
  }) : externalIds = Map.unmodifiable({
         for (final MapEntry<String, String> item in ids.entries)
           if (safeAddonRouteValue(item.key) && safeAddonRouteValue(item.value))
             item.key: item.value,
       });

  final Map<String, String> externalIds;
  final String scope;
  final String id;

  static const Set<String> providers = {
    'anilist',
    'mal',
    'shikimori',
    'tmdb',
    'imdb',
    'kitsu',
  };

  String? providerId(String provider) => switch (provider) {
    'mal' => externalIds['mal'] ?? externalIds['myanimelist'],
    _ => externalIds[provider],
  };

  bool matches(MediaIdentity other) {
    if (scope == other.scope && id == other.id) return true;
    if (_conflictingMalAliases || other._conflictingMalAliases) return false;
    var matched = false;
    for (final String provider in providers) {
      final String? first = providerId(provider);
      final String? second = other.providerId(provider);
      if (first == null || second == null) continue;
      if (first != second) return false;
      matched = true;
    }
    return matched;
  }

  bool get _conflictingMalAliases =>
      externalIds['mal'] != null &&
      externalIds['myanimelist'] != null &&
      externalIds['mal'] != externalIds['myanimelist'];
}

class EpisodeMapping {
  const EpisodeMapping({
    required this.videoId,
    this.season,
    this.episode,
    this.absolute,
    this.cour,
    this.kind = 'regular',
  });

  final String videoId;
  final int? season;
  final int? episode;
  final int? absolute;
  final int? cour;
  final String kind;

  static String? resolve(
    Iterable<EpisodeMapping> episodes,
    EpisodeMapping requested,
  ) {
    if (requested.videoId.isEmpty &&
        requested.absolute == null &&
        (requested.season == null || requested.episode == null)) {
      return null;
    }
    final Set<String> matches = {
      for (final EpisodeMapping candidate in episodes)
        if (candidate.kind == requested.kind &&
            (requested.videoId.isEmpty ||
                candidate.videoId == requested.videoId) &&
            (requested.cour == null || candidate.cour == requested.cour) &&
            (requested.absolute == null ||
                candidate.absolute == requested.absolute) &&
            (requested.season == null ||
                candidate.season == requested.season) &&
            (requested.episode == null ||
                candidate.episode == requested.episode))
          candidate.videoId,
    };
    return matches.length == 1 ? matches.single : null;
  }
}
