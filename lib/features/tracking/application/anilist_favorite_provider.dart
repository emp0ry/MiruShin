import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/media_item.dart';
import '../../library/application/canonical_library_repository.dart';
import '../../settings/application/settings_state.dart';
import '../data/anilist_api_client.dart';
import '../domain/tracking_sync_models.dart';
import 'tracker_sync_coordinator.dart';

final anilistFavoriteProvider =
    NotifierProvider<AniListFavoriteController, Map<String, bool>>(
      AniListFavoriteController.new,
    );

/// Newly favourited media can appear immediately while AniList is syncing.
final aniListRecentlyFavouritedItemsProvider =
    NotifierProvider<AniListRecentlyFavouritedItems, Map<String, MediaItem>>(
      AniListRecentlyFavouritedItems.new,
    );

class AniListRecentlyFavouritedItems extends Notifier<Map<String, MediaItem>> {
  @override
  Map<String, MediaItem> build() {
    ref.watch(settingsProvider.select((settings) => settings.anilistViewerId));
    return const {};
  }

  void record(MediaItem item, bool favourite) {
    final id = aniListMediaIdOf(item);
    if (id == null) return;
    final next = Map<String, MediaItem>.of(state);
    if (favourite) {
      next[id.toString()] = item;
    } else {
      next.remove(id.toString());
    }
    state = next;
  }
}

final _canonicalFavoritesProvider =
    StreamProvider<List<LocalMediaFavoriteState>>((ref) async* {
      final repository = ref.watch(canonicalLibraryRepositoryProvider);
      final store = ref.watch(trackingSyncStoreProvider);
      yield await store.loadFavorites();
      yield* repository.watchFavorites();
    });

final anilistMediaFavoriteStatusProvider = FutureProvider.autoDispose
    .family<bool?, int>((Ref ref, int mediaId) async {
      ref.watch(
        settingsProvider.select(
          (settings) => (settings.anilistViewerId, settings.anilistAccessToken),
        ),
      );
      final SettingsState settings = ref.read(settingsProvider);
      final String token = settings.anilistAccessToken.trim();
      if (token.isEmpty) return null;
      return AniListApiClient(
        accessToken: token,
      ).fetchMediaFavouriteStatus(mediaId);
    });

class AniListFavoriteController extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() {
    final favorites =
        ref.watch(_canonicalFavoritesProvider).asData?.value ??
        const <LocalMediaFavoriteState>[];
    return <String, bool>{
      for (final LocalMediaFavoriteState favorite in favorites)
        for (final String key in favoriteIdentityKeys(favorite.identity))
          key: favorite.favorite,
    };
  }

  Future<void> toggle({required MediaItem item, required bool current}) async {
    final MediaIdentity identity = MediaIdentity.fromExternalIds(
      item.externalIds,
      mediaId: item.id,
    );
    final bool next = !current;
    final repository = ref.read(canonicalLibraryRepositoryProvider);
    await ref
        .read(trackerSyncCoordinatorProvider)
        .pushFavorite(mediaItem: item, favorite: next);
    if (!ref.mounted ||
        ref.read(canonicalLibraryRepositoryProvider) != repository) {
      return;
    }
    // The heart changes only after SQLite committed the desired value and its
    // durable outbox. Network delivery remains asynchronous and idempotent.
    state = <String, bool>{
      ...state,
      for (final String key in favoriteIdentityKeys(identity)) key: next,
    };
    final int? mediaId = aniListMediaIdOf(item);
    if (mediaId != null) {
      ref
          .read(aniListRecentlyFavouritedItemsProvider.notifier)
          .record(item, next);
      ref.invalidate(anilistMediaFavoriteStatusProvider(mediaId));
    }
  }
}

Iterable<String> favoriteIdentityKeys(MediaIdentity identity) sync* {
  yield identity.localId;
  if (identity.anilistId != null) yield 'anilist:${identity.anilistId}';
  if (identity.malId != null) yield 'mal:${identity.malId}';
  if (identity.shikimoriId != null) {
    yield 'shikimori:${identity.shikimoriId}';
  }
}

bool? localFavoriteFor(Map<String, bool> favorites, MediaIdentity identity) {
  for (final String key in favoriteIdentityKeys(identity)) {
    final bool? value = favorites[key];
    if (value != null) return value;
  }
  return null;
}

int? aniListMediaIdOf(MediaItem item) {
  final String? externalId = item.externalIds['anilist'];
  final int? parsedExternal = int.tryParse(externalId ?? '');
  if (parsedExternal != null) return parsedExternal;

  final List<String> parts = item.id.split(':');
  if (parts.length >= 2 && parts.first == 'anilist') {
    return int.tryParse(parts.last);
  }
  return null;
}

bool isAniListMangaItem(MediaItem item) {
  return item.externalIds['anilist_type'] == 'MANGA' ||
      item.id.toLowerCase().startsWith('anilist:manga:');
}

bool aniListItemIsFavourite(MediaItem item) {
  return item.externalIds['anilist_is_favourite'] == 'true';
}
