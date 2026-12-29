import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../library/application/local_library_provider.dart';
import '../../metadata/application/metadata_providers.dart' show isAniListManga;
import '../../tracking/application/anilist_library_provider.dart';
import '../../tracking/application/tracker_library_provider.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import 'catalog_mode.dart';

enum CatalogLibraryScope { board, anime, manga }

// Build the index when the library changes, not when scrolling or searching.
// Board already has the local manga collection for Continue Reading.
final catalogLibraryProvider = Provider.autoDispose
    .family<CatalogLibrary, CatalogLibraryScope>((ref, scope) {
      if (ref.watch(catalogModeProvider) == CatalogMode.tmdb) {
        return CatalogLibrary(local: ref.watch(localLibraryProvider));
      }
      List<AniListAnimeListFolder> folders(bool manga) {
        final local = ref
            .watch(
              manga
                  ? trackerLocalMangaLibraryProvider
                  : trackerLocalAnimeLibraryProvider,
            )
            .asData
            ?.value;
        if (manga && scope == CatalogLibraryScope.board) {
          return local?.folders ?? const [];
        }
        final remote = ref.watch(
          manga ? anilistMangaListProvider : anilistAnimeListProvider,
        );
        return effectiveTrackerAnimeLibrary(
          providerFolders: remote.asData?.value ?? const [],
          local: local,
          optimistic: manga
              ? const []
              : ref.watch(trackerLibraryOptimisticMutationsProvider),
          useLocalFallback: !remote.hasValue,
        );
      }

      return CatalogLibrary(
        anime: scope == CatalogLibraryScope.manga ? const [] : folders(false),
        manga: scope == CatalogLibraryScope.anime ? const [] : folders(true),
      );
    });

typedef _Key = (bool, String);

/// Exact catalog IDs take precedence. The same provider number can identify
/// unrelated anime and manga, so aliases are always scoped to the media kind.
class CatalogLibrary {
  CatalogLibrary({
    this.anime = const [],
    this.manga = const [],
    this.local = const [],
  }) {
    for (final (isManga, folders) in [(false, anime), (true, manga)]) {
      for (final folder in folders) {
        for (final entry in folder.entries) {
          final item = entry.mediaItem;
          if (item.id.isNotEmpty) _entries[(isManga, item.id)] = entry;
          for (final alias in _aliases(item)) {
            _entries.putIfAbsent((isManga, alias), () => entry);
          }
        }
      }
    }
    for (final saved in local) {
      final item = saved.mediaItem;
      if (item.type == MediaType.anime || item.type == MediaType.manga) {
        _local[item.id] = saved.status.label;
      }
    }
  }

  final List<AniListAnimeListFolder> anime;
  final List<AniListAnimeListFolder> manga;
  final List<LibraryItem> local;

  Iterable<MediaItem> get searchItems sync* {
    for (final saved in local) {
      yield saved.mediaItem;
    }
    for (final folder in anime.followedBy(manga)) {
      for (final entry in folder.entries) {
        yield entry.mediaItem;
      }
    }
  }

  final _entries = <_Key, AniListAnimeListEntry>{};
  final _local = <String, String>{};

  static Iterable<String> _aliases(MediaItem item) sync* {
    final ids = MediaIdentity.fromExternalIds(
      item.externalIds,
      mediaId: item.id,
    );
    if (ids.anilistId != null) yield 'anilist:${ids.anilistId}';
    if (ids.malId != null) yield 'mal:${ids.malId}';
    if (ids.shikimoriId != null) yield 'shikimori:${ids.shikimoriId}';
  }

  ({AniListAnimeListEntry? entry, String? status}) lookup(MediaItem item) {
    final entry = _entryFor(item);
    return (entry: entry, status: _statusKey(item, entry));
  }

  AniListAnimeListEntry? _entryFor(MediaItem item) {
    if (_entries.isEmpty) return null;
    final manga = isAniListManga(item);
    final direct = _entries[(manga, item.id)];
    if (direct != null) return direct;
    for (final alias in _aliases(item)) {
      final found = _entries[(manga, alias)];
      if (found != null) return found;
    }
    return null;
  }

  String? _statusKey(MediaItem item, AniListAnimeListEntry? entry) {
    if (entry == null) return _local[item.id];
    return switch (entry.status) {
      AniListListStatus.current =>
        isAniListManga(item) ? 'Reading' : 'Watching',
      AniListListStatus.repeating =>
        isAniListManga(item) ? 'Rereading' : 'Rewatching',
      _ => entry.status.label,
    };
  }
}
