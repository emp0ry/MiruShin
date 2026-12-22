import 'package:flutter/foundation.dart' show immutable, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/anime_episode_metadata_client.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../metadata/domain/tmdb_media_identity.dart';
import '../../tracking/domain/tracking_sync_models.dart' as tracking;

final addonAnimeMappingProvider = Provider<AnimeEpisodeMetadataClient>(
  (_) => AnimeEpisodeMetadataClient(),
);

/// A title to look up addon IDs for. A page can pass the same title as a new
/// object on every rebuild, so only the fields the lookup reads are compared.
/// Comparing objects would restart the lookup, and the page, without end.
@immutable
class LibraryAddonTitle {
  const LibraryAddonTitle(this.item);

  final MediaItem item;

  @override
  bool operator ==(Object other) =>
      other is LibraryAddonTitle &&
      other.item.id == item.id &&
      other.item.type == item.type &&
      mapEquals(other.item.externalIds, item.externalIds);

  @override
  int get hashCode => Object.hash(item.id, item.type);
}

final libraryAddonIdentityProvider = FutureProvider.autoDispose
    .family<LibraryAddonIdentity, LibraryAddonTitle>((ref, title) async {
      final item = title.item;
      final AnimeEpisodeMetadataClient anime = ref.watch(
        addonAnimeMappingProvider,
      );
      final TmdbMetadataProvider? tmdb = ref.watch(tmdbProviderProvider);
      final shikimori = ref.watch(shikimoriClientProvider);
      final Map<String, String> ids = establishedAddonIds(item);
      if (item.type == MediaType.anime) {
        final conflicts = conflictingAddonIds(item);
        for (final String provider in ['anilist', 'mal', 'kitsu']) {
          final int? value = int.tryParse(ids[provider] ?? '');
          if (value == null) continue;
          try {
            final Map<String, Object?>? response = await anime
                .fetchAniZipMappings(provider, value)
                .timeout(const Duration(seconds: 2));
            if (response != null) {
              final Map<String, String> mapped = {
                for (final (String name, String field) in [
                  ('anilist', 'anilistId'),
                  ('mal', 'malId'),
                  ('kitsu', 'kitsuId'),
                ])
                  if (!conflicts.contains(name))
                    if (int.tryParse(response[field]?.toString() ?? '')
                        case final int id when id > 0)
                      name: id.toString(),
              };
              // If trusted existing providers disagree, do not extend the identity.
              if (!mapped.entries.any(
                (entry) =>
                    ids[entry.key] != null && ids[entry.key] != entry.value,
              )) {
                for (final MapEntry<String, String> entry in mapped.entries) {
                  ids.putIfAbsent(entry.key, () => entry.value);
                }
              }
              break;
            }
          } on Object {
            // Offline or unavailable mapping data leaves the original IDs usable.
          }
        }
        final mal = int.tryParse(ids['mal'] ?? '');
        if (ids['shikimori'] == null &&
            !conflicts.contains('shikimori') &&
            mal != null) {
          try {
            final franchise = await shikimori
                .fetchAnimeFranchise(mal)
                .timeout(const Duration(seconds: 4));
            final exact = franchise.members
                .where(
                  (member) => member.malId == mal && member.shikimoriId > 0,
                )
                .map((member) => member.shikimoriId)
                .toSet();
            if (exact.length == 1) ids['shikimori'] = exact.single.toString();
          } on Object {
            // Keep verified mappings independent of the supplementary service.
          }
        }
      }
      if (TmdbMediaIdentity.fromMediaItem(item)
          case final TmdbMediaIdentity identity
          when tmdb != null &&
              ids['tmdb'] != null &&
              ids['imdb'] == null &&
              !conflictingAddonIds(item).contains('imdb') &&
              (item.type != MediaType.anime ||
                  (identity.kind == TmdbMediaKind.movie &&
                      item.externalIds['anilist_format'] == 'MOVIE'))) {
        try {
          final String? imdb = await tmdb.imdbIdForTmdbMedia(identity);
          if (imdb != null) ids['imdb'] = imdb;
        } on Object {
          // Keep explicit identities if the app's metadata provider is offline.
        }
      }
      return LibraryAddonIdentity(item, Map.unmodifiable(ids));
    });

Map<String, String> establishedAddonIds(MediaItem item) {
  final tracking.MediaIdentity identity = tracking
      .MediaIdentity.fromExternalIds(item.externalIds, mediaId: item.id);
  final TmdbMediaIdentity? tmdb = TmdbMediaIdentity.fromMediaItem(item);
  final String imdb = item.externalIds['imdb'] ?? _imdbFromMediaId(item.id);
  final int? kitsu = int.tryParse(
    item.externalIds['kitsu'] ??
        (item.id.startsWith('kitsu:') ? item.id.split(':').last : ''),
  );
  final conflicts = conflictingAddonIds(item);
  return {
    if (identity.anilistId case final int id) 'anilist': id.toString(),
    if ((identity.malId ?? _malAlias(item)) case final int id)
      'mal': id.toString(),
    if (identity.shikimoriId case final int id) 'shikimori': id.toString(),
    if (tmdb != null) 'tmdb': tmdb.id.toString(),
    if (kitsu != null && kitsu > 0) 'kitsu': kitsu.toString(),
    if (RegExp(r'^tt\d+$').hasMatch(imdb)) 'imdb': imdb,
  }..removeWhere((provider, _) => conflicts.contains(provider));
}

Set<String> conflictingAddonIds(MediaItem item) {
  final parts = item.id.split(':');
  final conflicts = <String>{};
  final malAlias = _malAlias(item);
  final declaredMal = int.tryParse(item.externalIds['mal'] ?? '');
  final canonicalImdb = _imdbFromMediaId(item.id);
  final declaredImdb = item.externalIds['imdb'];
  if (canonicalImdb.isNotEmpty &&
      declaredImdb != null &&
      canonicalImdb != declaredImdb) {
    conflicts.add('imdb');
  }
  if (malAlias != null && declaredMal != null && malAlias != declaredMal) {
    conflicts.add('mal');
  }
  if (parts.length >= 2 &&
      const {
        'anilist',
        'mal',
        'shikimori',
        'kitsu',
        'tmdb',
      }.contains(parts.first)) {
    final canonical = int.tryParse(parts.last);
    final declared =
        int.tryParse(item.externalIds[parts.first] ?? '') ??
        (parts.first == 'mal' ? malAlias : null);
    if (canonical != null && declared != null && canonical != declared) {
      conflicts.add(parts.first);
    }
  }
  final tmdb = TmdbMediaIdentity.fromMediaItem(item);
  if (tmdb != null) {
    final bool movie =
        item.type == MediaType.movie ||
        (item.type == MediaType.anime &&
            item.externalIds['anilist_format'] == 'MOVIE');
    final bool tv =
        item.type == MediaType.series ||
        (item.type == MediaType.anime && !movie);
    if ((movie && tmdb.kind != TmdbMediaKind.movie) ||
        (tv && tmdb.kind != TmdbMediaKind.tv) ||
        (parts.length == 3 &&
            parts.first == 'tmdb' &&
            parts[1] != tmdb.kind.name)) {
      conflicts.add('tmdb');
    }
  }
  return conflicts;
}

int? _malAlias(MediaItem item) {
  final int? value = int.tryParse(item.externalIds['myanimelist'] ?? '');
  return value != null && value > 0 ? value : null;
}

String _imdbFromMediaId(String id) {
  final String value = id.startsWith('imdb:') ? id.substring(5) : id;
  return RegExp(r'^tt\d+$').hasMatch(value) ? value : '';
}

/// Anime relation entries have their own episode numbering and tracker IDs.
List<MediaItem> relatedAnimeAddonEntries(MediaItem anime) {
  if (anime.type != MediaType.anime) return const [];
  final Map<String, String> parentIds = establishedAddonIds(anime);
  final entries = <MediaItem>[];
  final counts = <String, int>{};
  for (final MediaSeason relation in anime.seasons) {
    final ids = establishedAddonIds(
      MediaItem.fromJson({
        'type': 'anime',
        'externalIds': {
          ...relation.externalIds,
          if (relation.format.isNotEmpty) 'anilist_format': relation.format,
        },
      }),
    );
    final String? anilist = ids['anilist'];
    final String? mal = ids['mal'];
    if ((anilist == null && mal == null) ||
        (anilist != null && anilist == parentIds['anilist']) ||
        (mal != null && mal == parentIds['mal']) ||
        relation.name.trim().isEmpty ||
        (relation.episodeCount <= 0 && relation.format != 'MOVIE')) {
      continue;
    }
    if (anilist != null) {
      counts.update(
        'anilist:$anilist',
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    if (mal != null) {
      counts.update('mal:$mal', (count) => count + 1, ifAbsent: () => 1);
    }
    entries.add(
      MediaItem.fromJson({
        'id': anilist != null ? 'anilist:$anilist' : 'mal:$mal',
        'type': 'anime',
        'title': relation.name,
        'originalTitle': relation.originalName,
        'posterUrl': relation.posterUrl,
        'episodeCount': relation.episodeCount,
        'aliases': relation.aliases,
        'externalIds': {
          ...ids,
          if (relation.format.isNotEmpty) 'anilist_format': relation.format,
        },
      }),
    );
  }
  return entries
      .where(
        (entry) =>
            (counts['anilist:${entry.externalIds['anilist']}'] ?? 0) <= 1 &&
            (counts['mal:${entry.externalIds['mal']}'] ?? 0) <= 1,
      )
      .toList(growable: false);
}

class LibraryAddonIdentity {
  const LibraryAddonIdentity(this.item, this.ids);

  final MediaItem item;
  final Map<String, String> ids;

  bool get movie =>
      item.type == MediaType.movie ||
      (item.type == MediaType.anime &&
          item.externalIds['anilist_format'] == 'MOVIE');
  String get videoType => movie ? 'movie' : 'series';
  List<String> get streamTypes => [
    if (item.type == MediaType.anime) 'anime',
    videoType,
  ];

  List<String> videoIds(int season, int episode) {
    if (season < 0 ||
        episode < 1 ||
        item.type == MediaType.manga ||
        conflictingAddonIds(item).isNotEmpty) {
      return const [];
    }
    final String? imdb = ids['imdb'];
    final String? tmdb = ids['tmdb'];
    if (item.type == MediaType.anime) {
      // These namespaces identify a specific anime entry. Do not turn an
      // AniList ordinal into an IMDb season/episode, even when the series
      // shares an IMDb mapping.
      return [
        if (movie && imdb != null) imdb,
        if (movie &&
            tmdb != null &&
            TmdbMediaIdentity.fromMediaItem(item)?.kind == TmdbMediaKind.movie)
          'tmdb:$tmdb',
        for (final String name in ['kitsu', 'anilist', 'mal', 'shikimori'])
          if (ids[name] case final String id)
            if (movie || season == 1)
              movie ? '$name:$id' : '$name:$id:$episode',
      ];
    }
    return [
      if (imdb != null) movie ? imdb : '$imdb:$season:$episode',
      if (tmdb != null) movie ? 'tmdb:$tmdb' : 'tmdb:$tmdb:$season:$episode',
    ];
  }
}

/// Uses numbers known by the title's own provider. Anime numbering is local to
/// the entry, including split cours, and must never become an IMDb TV ordinal.
Map<int, List<int>> libraryAddonEpisodeNumbers(
  MediaItem item, {
  Iterable<int> animeMetadataNumbers = const [],
  DateTime? now,
}) {
  List<int> numbered(int count) =>
      List.generate(count.clamp(0, 10000), (index) => index + 1);

  if (item.type == MediaType.series) {
    return {
      for (final season in item.seasons)
        if (season.seasonNumber >= 0 && season.episodeCount > 0)
          season.seasonNumber: numbered(season.episodeCount),
    };
  }
  if ((item.episodeCount ?? 0) > 0) return {1: numbered(item.episodeCount!)};
  if (item.type != MediaType.anime) return const {};
  final at = now ?? DateTime.now();
  final airing = AnimeAiringSchedule.forLibrary(item, now: at);
  final aired = airing.airedEpisodes(at);
  final shikimori = int.tryParse(
    item.externalIds[shikimoriEpisodesAiredKey] ?? '',
  );
  final bound = aired ?? shikimori;
  if (bound != null && bound >= 0) {
    return bound == 0 ? const {} : {1: numbered(bound)};
  }
  final episodes =
      animeMetadataNumbers
          .where((number) => number > 0 && number <= 10000)
          .toSet()
          .toList()
        ..sort();
  return episodes.isEmpty ? const {} : {1: episodes};
}
