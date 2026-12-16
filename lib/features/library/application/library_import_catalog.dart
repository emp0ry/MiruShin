import 'package:collection/collection.dart';

import '../../../shared/models/media_item.dart';
import '../../metadata/data/shikimori_client.dart';
import '../../tracking/data/anilist_api_client.dart';
import '../../tracking/domain/tracking_sync_models.dart';

/// Export files contain progress but no trusted age classification. Fetch the
/// public catalog cards in batches. Never send scores, notes or the file.
Future<List<UserMediaState>> resolveLibraryImport(
  List<UserMediaState> candidates, {
  required AniListApiClient anilist,
  required ShikimoriClient shikimori,
  required bool Function() isCurrent,
  required void Function(int count) onProgress,
}) async {
  final resolved = <UserMediaState>[];
  var checked = 0;
  for (final type in [MediaType.anime, MediaType.manga]) {
    final rows = candidates.where((row) => row.mediaItem.type == type).toList();
    for (final batch in rows.slices(50)) {
      if (!isCurrent()) return const [];
      final shikiIds = batch
          .map((row) => row.identity.shikimoriId)
          .nonNulls
          .toList();
      final linked = shikiIds.isEmpty
          ? const <int, int>{}
          : await shikimori.malIdsForShikimoriIds(
              shikiIds,
              manga: type == MediaType.manga,
            );
      if (!isCurrent()) return const [];
      int? malId(UserMediaState row) =>
          row.identity.malId ?? linked[row.identity.shikimoriId];
      final ids = batch.map(malId).nonNulls.toSet();
      final items = await anilist.fetchByMalIds(
        ids.toList(),
        mediaType: type == MediaType.manga ? 'MANGA' : 'ANIME',
      );
      final byMal = <int, MediaItem?>{};
      for (final item in items) {
        final id = int.tryParse(item.externalIds['mal'] ?? '');
        if (item.type != type ||
            id == null ||
            !ids.contains(id) ||
            (int.tryParse(item.externalIds['anilist'] ?? '') ?? 0) <= 0 ||
            !anilist.policy.allowsMedia(item)) {
          continue;
        }
        // Multiple AniList titles for one MAL ID are ambiguous.
        byMal[id] = byMal.containsKey(id) ? null : item;
      }
      for (final row in batch) {
        final item = byMal[malId(row)];
        if (item == null) continue;
        final identity = MediaIdentity.fromExternalIds(
          item.externalIds,
          mediaId: item.id,
        ).merge(row.identity);
        final media = item.copyWith(
          episodeCount: item.episodeCount ?? row.mediaItem.episodeCount,
          externalIds: {
            if (row.mediaItem.externalIds['volumes'] case final String volumes)
              'volumes': volumes,
            ...item.externalIds,
          },
        );
        resolved.add(row.withIdentity(identity).withMediaItem(media));
      }
      checked += batch.length;
      onProgress(checked);
    }
  }
  return resolved;
}
