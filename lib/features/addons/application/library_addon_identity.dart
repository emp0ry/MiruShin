import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/anime_episode_metadata_client.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../metadata/domain/tmdb_media_identity.dart';
import '../../tracking/domain/tracking_sync_models.dart' as tracking;

final addonAnimeMappingProvider = Provider<AnimeEpisodeMetadataClient>(
  (_) => AnimeEpisodeMetadataClient(),
);

final libraryAddonIdentityProvider = FutureProvider.autoDispose
    .family<LibraryAddonIdentity, MediaItem>((ref, item) async {
      final AnimeEpisodeMetadataClient anime = ref.watch(
        addonAnimeMappingProvider,
      );
      final TmdbMetadataProvider? tmdb = ref.watch(tmdbProviderProvider);
      final Map<String, String> ids = establishedAddonIds(item);
      if (item.type == MediaType.anime) {
        for (final String provider in ['anilist', 'mal', 'kitsu']) {
          final int? value = int.tryParse(ids[provider] ?? '');
          if (value == null) continue;
          try {
            final Map<String, Object?>? response = await anime
                .fetchAniZipMappings(provider, value);
            if (response != null) {
              final Map<String, String> mapped = {
                for (final (String name, String field) in [
                  ('anilist', 'anilistId'),
                  ('mal', 'malId'),
                  ('kitsu', 'kitsuId'),
                ])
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
      } else if (TmdbMediaIdentity.fromMediaItem(item)
          case final TmdbMediaIdentity identity
          when tmdb != null && ids['imdb'] == null) {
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
  final String imdb = item.externalIds['imdb'] ?? '';
  final int? kitsu = int.tryParse(
    item.externalIds['kitsu'] ??
        (item.id.startsWith('kitsu:') ? item.id.split(':').last : ''),
  );
  return {
    if (identity.anilistId case final int id) 'anilist': id.toString(),
    if (identity.malId case final int id) 'mal': id.toString(),
    if (identity.shikimoriId case final int id) 'shikimori': id.toString(),
    if (tmdb != null) 'tmdb': tmdb.id.toString(),
    if (kitsu != null && kitsu > 0) 'kitsu': kitsu.toString(),
    if (RegExp(r'^tt\d+$').hasMatch(imdb)) 'imdb': imdb,
  };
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

  List<String> videoIds(int season, int episode) {
    if (season < 0 || episode < 1 || item.type == MediaType.manga) {
      return const [];
    }
    final String? imdb = ids['imdb'];
    final String? tmdb = ids['tmdb'];
    if (item.type == MediaType.anime) {
      // These namespaces identify a specific anime entry. Do not turn an
      // AniList ordinal into an IMDb season/episode, even when the series
      // shares an IMDb mapping.
      return [
        for (final String name in ['kitsu', 'anilist', 'mal', 'shikimori'])
          if (ids[name] case final String id)
            movie ? '$name:$id' : '$name:$id:$episode',
      ];
    }
    return [
      if (imdb != null) movie ? imdb : '$imdb:$season:$episode',
      if (tmdb != null) movie ? 'tmdb:$tmdb' : 'tmdb:$tmdb:$season:$episode',
    ];
  }
}
