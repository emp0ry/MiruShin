import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/metadata_cache_store.dart';
import '../../../core/env/env.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_cache_provider.dart';
import '../../metadata/application/metadata_providers.dart';
import '../../metadata/data/tmdb_metadata_provider.dart';
import '../../metadata/domain/tmdb_media_identity.dart';
import '../../settings/application/settings_state.dart';
import '../data/fanart_tv_client.dart';
import '../domain/fanart_gallery.dart';

typedef ResolveAnimeTmdbIdentity =
    Future<TmdbMediaIdentity?> Function(MediaItem item);
typedef ResolveTmdbTvdbId = Future<int?> Function(int tmdbId);
typedef ResolveAniListMappings = Future<Map<String, Object?>?> Function(int id);

class FanartIdentityResolver {
  const FanartIdentityResolver({
    this.resolveAnimeTmdbIdentity,
    this.resolveTmdbTvdbId,
    this.resolveAniListMappings,
  });

  final ResolveAnimeTmdbIdentity? resolveAnimeTmdbIdentity;
  final ResolveTmdbTvdbId? resolveTmdbTvdbId;
  final ResolveAniListMappings? resolveAniListMappings;

  Future<FanartIdentity?> resolve(MediaItem item) async {
    TmdbMediaIdentity? tmdb = TmdbMediaIdentity.fromMediaItem(item);
    final existingTvdb = int.tryParse(item.externalIds['tvdb'] ?? '');
    final isKnownMovie =
        item.type == MediaType.movie ||
        tmdb?.kind == TmdbMediaKind.movie ||
        item.externalIds['anilist_format'] == 'MOVIE';
    if (!isKnownMovie &&
        (item.type == MediaType.series || item.type == MediaType.anime) &&
        existingTvdb != null &&
        existingTvdb > 0) {
      return FanartIdentity(id: existingTvdb, kind: FanartMediaKind.tv);
    }
    if (tmdb?.kind != TmdbMediaKind.movie && item.type == MediaType.anime) {
      final identity = await _resolveAniList(item, isKnownMovie: isKnownMovie);
      if (identity != null) return identity;
      tmdb ??= await resolveAnimeTmdbIdentity?.call(item);
    }
    if (tmdb == null) return null;

    if (tmdb.kind == TmdbMediaKind.movie) {
      return FanartIdentity(id: tmdb.id, kind: FanartMediaKind.movie);
    }

    final int? tvdbId = existingTvdb != null && existingTvdb > 0
        ? existingTvdb
        : await resolveTmdbTvdbId?.call(tmdb.id);
    if (tvdbId == null || tvdbId <= 0) return null;
    return FanartIdentity(id: tvdbId, kind: FanartMediaKind.tv);
  }

  Future<FanartIdentity?> _resolveAniList(
    MediaItem item, {
    required bool isKnownMovie,
  }) async {
    final rawId = RegExp(r'^anilist:([0-9]+)$').firstMatch(item.id)?.group(1);
    final anilistId = int.tryParse(rawId ?? '');
    if (anilistId == null ||
        anilistId <= 0 ||
        (item.externalIds['anilist'] != null &&
            item.externalIds['anilist'] != '$anilistId')) {
      return null;
    }

    final Map<String, Object?>? mappings;
    try {
      mappings = await resolveAniListMappings?.call(anilistId);
    } on Exception {
      // The optional catalog lookup can fail independently of TMDB.
      return null;
    }
    if (mappings?['anilistId'] != anilistId) return null;
    final format = item.externalIds['anilist_format'];
    final mappedType = mappings?['type'];
    if (mappedType == 'MOVIE' && (isKnownMovie || format == null)) {
      final id = mappings?['tmdbId'];
      if (id is int && id > 0) {
        return FanartIdentity(id: id, kind: FanartMediaKind.movie);
      }
    } else if (!isKnownMovie &&
        (mappedType == 'TV' || mappedType == 'TV_SHORT')) {
      final id = mappings?['tvdbId'];
      if (id is int && id > 0) {
        return FanartIdentity(id: id, kind: FanartMediaKind.tv);
      }
    }
    return null;
  }
}

class FanartGalleryRepository {
  FanartGalleryRepository({
    required FanartIdentityResolver identityResolver,
    required FanartTvClient client,
    required MetadataCacheStore cache,
  }) : _identityResolver = identityResolver,
       _client = client,
       _cache = cache;

  final FanartIdentityResolver _identityResolver;
  final FanartTvClient _client;
  final MetadataCacheStore _cache;
  final Map<String, Future<FanartGallery>> _requests =
      <String, Future<FanartGallery>>{};

  Future<FanartGallery> galleryFor(MediaItem item) {
    return _requests.putIfAbsent(
      item.id,
      () => _load(item).whenComplete(() {
        _requests.remove(item.id);
      }),
    );
  }

  Future<FanartGallery> _load(MediaItem item) async {
    final String cacheKey = 'fanart.gallery.v2.${item.id}';
    final Map<String, dynamic>? cached = await _cache.read(cacheKey);
    if (cached != null) {
      try {
        final FanartGallery gallery = FanartGallery.fromJson(cached);
        if (gallery.isNotEmpty) return gallery;
      } catch (_) {
        // Ignore a malformed old entry and replace it from the network.
      }
    }

    final FanartIdentity? identity = await _identityResolver.resolve(item);
    if (identity == null) return FanartGallery.empty;
    final FanartGallery gallery = await _client.fetchGallery(identity);
    if (gallery.isNotEmpty) await _cache.write(cacheKey, gallery.toJson());
    return gallery;
  }
}

class FanartGalleryRequest {
  const FanartGalleryRequest(this.item);

  final MediaItem item;

  @override
  bool operator ==(Object other) {
    return other is FanartGalleryRequest && other.item.id == item.id;
  }

  @override
  int get hashCode => item.id.hashCode;
}

final Provider<FanartTvClient?> fanartTvClientProvider =
    Provider<FanartTvClient?>((Ref ref) {
      final String userKey = ref.watch(
        settingsProvider.select(
          (SettingsState settings) => settings.fanartTvApiKey.trim(),
        ),
      );
      final String projectKey = Env.fanartTvApiKey.trim();
      if (projectKey.isEmpty && userKey.isEmpty) return null;
      return FanartTvClient(projectKey: projectKey, personalKey: userKey);
    });

final Provider<FanartIdentityResolver> fanartIdentityResolverProvider =
    Provider<FanartIdentityResolver>((Ref ref) {
      final TmdbMetadataProvider? tmdb = ref.watch(tmdbProviderProvider);
      final episodes = ref.watch(animeEpisodeMetadataClientProvider);
      return FanartIdentityResolver(
        resolveAniListMappings: (id) =>
            episodes.fetchAniZipMappings('anilist', id),
        resolveAnimeTmdbIdentity: tmdb?.resolveAnimeTmdbIdentity,
        resolveTmdbTvdbId: tmdb?.tvdbIdForTmdbTv,
      );
    });

final Provider<FanartGalleryRepository?> fanartGalleryRepositoryProvider =
    Provider<FanartGalleryRepository?>((Ref ref) {
      final FanartTvClient? client = ref.watch(fanartTvClientProvider);
      if (client == null) return null;
      return FanartGalleryRepository(
        identityResolver: ref.watch(fanartIdentityResolverProvider),
        client: client,
        cache: ref.watch(metadataCacheStoreProvider),
      );
    });

final fanartGalleryProvider = FutureProvider.autoDispose
    .family<FanartGallery, FanartGalleryRequest>((
      Ref ref,
      FanartGalleryRequest request,
    ) async {
      final FanartGalleryRepository? repository = ref.watch(
        fanartGalleryRepositoryProvider,
      );
      if (repository == null) return FanartGallery.empty;
      try {
        return await repository.galleryFor(request.item);
      } catch (_) {
        return FanartGallery.empty;
      }
    });
