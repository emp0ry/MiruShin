import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/content/distribution_profile.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/application/addon_capabilities.dart';
import '../../addons/application/addon_chapter.dart';
import '../../addons/application/addon_playback.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../addons/application/library_addon_identity.dart';
import '../../addons/application/universal_addons.dart';
import '../../addons/data/addon_transport.dart';
import '../../addons/domain/chapter_progress.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/domain/legacy_js_parsers.dart';
import '../../addons/protocol/addon_download_target.dart';
import '../../addons/protocol/addon_media.dart';
import '../../addons/protocol/addon_protocol.dart';
import '../../addons/protocol/addon_urls.dart';
import '../../addons/protocol/media_identity.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../player/domain/player_models.dart';
import '../../reader/reader_translations.dart';
import '../../watch/domain/normalized_models.dart';
import '../data/download_engine.dart';
import '../data/download_integrity.dart';
import '../data/download_store.dart';
import '../data/downloaded_chapter.dart';
import '../domain/download_identity.dart';
import '../domain/download_models.dart';
import 'download_episode_availability.dart';
import 'download_stream_candidates.dart';

/// Offline episodes and chapters require the native filesystem-backed store.
const bool offlineDownloadsAvailable = !kIsWeb;

typedef AddonChapterDownload = ({
  String chapterId,
  String chapterTitle,
  int ordinal,
  num? sourceNumber,
  int? trackerChapter,
  bool? sourceAllowsDownload,
});

final downloadStoreProvider = Provider<DownloadStore>((Ref ref) {
  return DownloadStore();
});

final downloadEngineProvider = Provider<DownloadEngine>((Ref ref) {
  return DownloadEngine();
});

final downloadsProvider =
    NotifierProvider<DownloadController, List<DownloadedEpisode>>(
      DownloadController.new,
    );

/// Share one filtered inventory between the library tab bar and its grid.
final downloadedTitlesProvider = Provider.autoDispose
    .family<List<DownloadedTitle>, ({CatalogMode catalog, bool manga})>((
      ref,
      scope,
    ) {
      if (!offlineDownloadsAvailable) return const [];
      ref.watch(downloadsProvider);
      final policy = ref.watch(metadataContentPolicyProvider);
      return ref
          .read(downloadsProvider.notifier)
          .titlesForCatalog(
            scope.catalog,
            manga: scope.manga,
            allowsRecordedSource: policy.allowsRecordedSource,
          );
    });

/// `addonId|episodeHref` -> status, for fast badge lookups in the episode picker.
final downloadedKeysProvider = Provider<Map<String, DownloadStatus>>((Ref ref) {
  final List<DownloadedEpisode> list = ref.watch(downloadsProvider);
  final Map<String, DownloadStatus> result = <String, DownloadStatus>{};
  for (final DownloadedEpisode episode in list) {
    final String key = '${episode.addonId}|${episode.episodeHref}';
    final DownloadStatus? current = result[key];
    if (current == null ||
        _downloadStatusPriority(episode.status) >
            _downloadStatusPriority(current)) {
      result[key] = episode.status;
    }
  }
  return result;
});

int _downloadStatusPriority(DownloadStatus status) => switch (status) {
  DownloadStatus.downloading => 5,
  DownloadStatus.queued => 4,
  DownloadStatus.paused => 3,
  DownloadStatus.failed => 2,
  DownloadStatus.completed => 1,
};

class DownloadController extends Notifier<List<DownloadedEpisode>> {
  late DownloadStore _store;
  late DownloadEngine _engine;
  final Map<String, CancelToken> _tokens = <String, CancelToken>{};
  Future<void>? _initFuture;
  bool _pumping = false;
  bool _closing = false;
  String? _rootPath;
  Timer? _persistTimer;
  Future<void>? _registryWrite;

  @override
  List<DownloadedEpisode> build() {
    _store = ref.read(downloadStoreProvider);
    _engine = ref.read(downloadEngineProvider);
    ref.onDispose(() {
      _persistTimer?.cancel();
      for (final CancelToken token in _tokens.values) {
        token.cancel('disposed');
      }
      _tokens.clear();
    });
    _initFuture ??= _init();
    return const <DownloadedEpisode>[];
  }

  Future<void> _init() async {
    if (!offlineDownloadsAvailable) return;
    _rootPath = await _store.rootPath();
    final List<DownloadedEpisode> loaded = await _store.load();
    if (_closing || !ref.mounted) return;
    // Anything left mid-flight from a previous run is re-queued so it resumes
    // automatically on launch. Explicitly paused/failed items are left alone.
    state = loaded
        .map(
          (DownloadedEpisode e) => e.status == DownloadStatus.downloading
              ? e.copyWith(status: DownloadStatus.queued)
              : e,
        )
        .toList(growable: false);
    unawaited(_cacheMissingArtworkForCompletedDownloads());
    unawaited(_pump());
  }

  Future<void> ensureLoaded() => _initFuture ??= _init();

  String? get rootPath => _rootPath;

  Future<DownloadedChapter?> chapterForReading(
    DownloadedEpisode episode,
  ) async {
    final root = _rootPath;
    if (root == null ||
        !episode.isComplete ||
        episode.kind != DownloadKind.manga) {
      return null;
    }
    try {
      return await DownloadedChapter.open(_store.videoPath(root, episode));
    } on Object {
      await _markDamaged(episode);
      return null;
    }
  }

  Future<bool> verifyForPlayback(DownloadedEpisode episode) async {
    final root = _rootPath;
    if (root == null || !episode.isComplete) return false;
    final path = _store.videoPath(root, episode);
    if (episode.kind == DownloadKind.manga) {
      return await chapterForReading(episode) != null;
    }
    if (await isOfflineMediaIntact(path)) {
      return true;
    }
    await _markDamaged(episode);
    return false;
  }

  Future<void> _markDamaged(DownloadedEpisode episode) async {
    if (!ref.mounted || _byId(episode.id)?.isComplete != true) return;
    _updateById(
      episode.id,
      (current) => current.copyWith(
        status: DownloadStatus.failed,
        error: 'Download is incomplete or damaged. Retry to repair it.',
      ),
    );
    await _persist();
  }

  // Queries

  DownloadedEpisode? _byId(String id) {
    for (final DownloadedEpisode e in state) {
      if (e.id == id) return e;
    }
    return null;
  }

  List<DownloadedTitle> titlesForCatalog(
    CatalogMode mode, {
    required bool manga,
    required bool Function(MediaItem) allowsRecordedSource,
  }) {
    return groupDownloadsByTitle(
      state
          .where(
            (episode) =>
                (episode.kind == DownloadKind.manga) == manga &&
                _matchesCatalog(episode.media, mode) &&
                allowsRecordedSource(episode.media),
          )
          .toList(growable: false),
    );
  }

  List<DownloadedEpisode> episodesFor(String mediaId) {
    return state
        .where((DownloadedEpisode e) => e.mediaId == mediaId)
        .toList(growable: false)
      ..sort((DownloadedEpisode a, DownloadedEpisode b) {
        final int s = a.seasonNumber.compareTo(b.seasonNumber);
        if (s != 0) return s;
        return a.episodeNumber.compareTo(b.episodeNumber);
      });
  }

  bool _matchesCatalog(MediaItem media, CatalogMode mode) {
    final bool isTmdb = media.id.startsWith('tmdb:');
    return mode == CatalogMode.tmdb ? isTmdb : !isTmdb;
  }

  // Mutations

  Future<bool> enqueueAddon(
    MediaPlaybackItem playback,
    MediaServer server,
  ) async {
    final target = server.addonDownload;
    if (!DistributionProfile.current.allowsAddonDownloads ||
        !playback.allowedBy(ref.read(metadataContentPolicyProvider)) ||
        !offlineDownloadsAvailable ||
        target == null ||
        playback.mediaType == MediaType.manga) {
      return false;
    }
    await ensureLoaded();
    if (!ref.mounted) return false;
    final addonId = 'network:${target.addonKey}';
    final preference = DownloadStreamPreference(
      serverId: server.id,
      serverTitle: server.name,
    );
    final episodeHref = playback.currentEpisodeId ?? server.id;
    final id = downloadEpisodeRecordId(
      mediaId: playback.id,
      addonId: addonId,
      episodeHref: episodeHref,
      seasonNumber: playback.seasonNumber,
      episodeNumber: playback.episodeNumber,
      streamPreference: preference,
    );
    if (_byId(id) != null) return false;
    final media = MediaItem.fromJson({
      'id': playback.id,
      'title': playback.title,
      'originalTitle': playback.originalTitle,
      'type': playback.mediaType.name,
      'posterUrl': playback.posterUrl,
      'backdropUrl': playback.backdropUrl,
      'externalIds': {
        ...playback.externalIds,
        if (playback.sourceRatings.isNotEmpty)
          'addon_source_ratings': playback.sourceRatings
              .map((rating) => rating.name)
              .join(','),
      },
      'genres': playback.contentMedia?.genres,
      'episodeCount': playback.episodeCount,
      'statusLabel': playback.mediaStatusLabel,
    });
    final now = DateTime.now();
    state = [
      ...state,
      DownloadedEpisode(
        id: id,
        mediaId: media.id,
        media: media,
        addonId: addonId,
        addonName: server.sourceName,
        episodeHref: episodeHref,
        episodeNumber: playback.episodeNumber,
        seasonNumber: playback.seasonNumber,
        episodeTitle: playback.subtitle,
        episodeImage: '',
        qualityLabel: server.name,
        kind: DownloadKind.mp4,
        relDir: _store.relDirFor(
          mediaId: media.id,
          addonId: addonId,
          seasonNumber: playback.seasonNumber,
          episodeNumber: playback.episodeNumber,
          streamPreference: preference,
        ),
        videoFileName: 'video.mp4',
        streamPreference: preference,
        episodeData: {
          'networkSource': {
            'addon': target.addonKey,
            'type': target.mediaType,
            'media': target.mediaId,
            'video': target.videoId,
            'source': target.sourceId,
            if (target.videoFingerprint case final String fingerprint)
              'videoFingerprint': fingerprint,
          },
        },
        createdAt: now,
        updatedAt: now,
      ),
    ];
    await _persist();
    unawaited(_pump());
    return true;
  }

  Future<bool> enqueueAddonChapter({
    required NetworkAddon addon,
    required AddonMedia title,
    required String chapterId,
    required String chapterTitle,
    required int ordinal,
    num? sourceNumber,
    int? trackerChapter,
    bool? sourceAllowsDownload,
    MediaItem? libraryManga,
  }) async {
    final added = await enqueueAddonChapters(
      addon: addon,
      title: title,
      libraryManga: libraryManga,
      chapters: [
        (
          chapterId: chapterId,
          chapterTitle: chapterTitle,
          ordinal: ordinal,
          sourceNumber: sourceNumber,
          trackerChapter: trackerChapter,
          sourceAllowsDownload: sourceAllowsDownload,
        ),
      ],
    );
    return added > 0;
  }

  /// Publish and save a selection together. The normal queue revalidates each
  /// chapter with its source immediately before downloading it.
  Future<int> enqueueAddonChapters({
    required NetworkAddon addon,
    required AddonMedia title,
    required List<AddonChapterDownload> chapters,
    MediaItem? libraryManga,
  }) async {
    if (chapters.isEmpty ||
        !offlineDownloadsAvailable ||
        !DistributionProfile.current.allowsAddonDownloads ||
        !addon.canRead(title.type) ||
        !downloadableAddonId(title.id)) {
      return 0;
    }
    await ensureLoaded();
    if (!ref.mounted || _closing) return 0;
    final addonId = 'network:${addon.key}';
    final titleHash = downloadTitleHash(addon.key, title.type, title.id);
    final local = MediaItem.fromJson({
      'id': 'addon:$titleHash',
      'title': title.title,
      'type': 'manga',
    });
    final matchesLibrary =
        libraryManga != null &&
        libraryManga.type == MediaType.manga &&
        MediaIdentity(
          establishedAddonIds(libraryManga),
          scope: 'library',
          id: libraryManga.id,
        ).matches(
          MediaIdentity(title.externalIds, scope: addon.key, id: title.id),
        );
    final existing = matchesLibrary ? libraryManga : local;
    final sourceRatings = {title.rating, addon.rating}
      ..remove(AddonRating.unknown);
    final media = existing.copyWith(
      externalIds: {
        ...existing.externalIds,
        if (sourceRatings.isNotEmpty)
          'addon_source_ratings': sourceRatings
              .map((rating) => rating.name)
              .join(','),
      },
    );
    if (!ref.read(metadataContentPolicyProvider).allowsRecordedSource(media)) {
      return 0;
    }

    final knownIds = state.map((item) => item.id).toSet();
    final added = <DownloadedEpisode>[];
    final now = DateTime.now();
    for (final chapter in chapters) {
      if (!downloadableAddonId(chapter.chapterId) ||
          !DistributionProfile.current.allowsAddonDownloadClaim(
            sourceAllows: chapter.sourceAllowsDownload == true,
            sourceDenies: chapter.sourceAllowsDownload == false,
          )) {
        continue;
      }
      final chapterHash = downloadChapterId(titleHash, chapter.chapterId);
      if (!knownIds.add(chapterHash)) continue;

      added.add(
        DownloadedEpisode(
          id: chapterHash,
          mediaId: media.id,
          media: media,
          addonId: addonId,
          addonName: addon.manifest.name,
          episodeHref: chapterHash,
          seasonNumber: 1,
          episodeNumber: chapter.ordinal.toDouble(),
          episodeTitle: chapter.chapterTitle,
          episodeImage: '',
          qualityLabel: '',
          kind: DownloadKind.manga,
          relDir: _store.relDirFor(
            mediaId: media.id,
            addonId: addonId,
            seasonNumber: 1,
            episodeNumber: 1,
            streamPreference: DownloadStreamPreference(serverId: chapterHash),
          ),
          videoFileName: downloadedChapterFileName,
          episodeData: {
            if (matchesLibrary && chapter.trackerChapter != null)
              'trackerChapter': chapter.trackerChapter,
            // Source numbering can include extras and gaps. It never grants
            // permission to update a tracker.
            if (chapter.sourceNumber?.isFinite == true)
              'networkNumber': chapter.sourceNumber,
            'networkChapter': chapter.chapterId,
            'networkTitle': title.id,
            'networkType': title.type,
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
    }
    if (added.isEmpty) return 0;

    state = [...state, ...added];
    await _persist();
    if (ref.mounted) unawaited(_pump());
    return added.length;
  }

  Future<bool> enqueue({
    required MediaItem item,
    required LegacyJsSearchResult source,
    required LegacyJsEpisode episode,
    required int seasonNumber,
    int? availableEpisodeLimit,
    DownloadStreamPreference streamPreference = DownloadStreamPreference.empty,
  }) async {
    if (!offlineDownloadsAvailable || isReadingMedia(item)) return false;
    await ensureLoaded();
    final String id = downloadEpisodeRecordId(
      mediaId: item.id,
      addonId: source.addonId,
      episodeHref: episode.href,
      seasonNumber: seasonNumber,
      episodeNumber: episode.number,
      streamPreference: streamPreference,
    );
    if (_hasDownloadTarget(
      mediaId: item.id,
      addonId: source.addonId,
      episode: episode,
      seasonNumber: seasonNumber,
      streamPreference: streamPreference,
    )) {
      return false;
    }

    final LegacyJsInstalledAddon? addon = ref
        .read(legacyJsAddonsProvider)
        .byId(source.addonId);
    final String addonName = addon?.manifest.sourceName.isNotEmpty == true
        ? addon!.manifest.sourceName
        : source.addonName;
    // The actual resolved stream is sniffed in _process; queued records use a
    // harmless placeholder so unreliable module-level hints don't persist.
    const DownloadKind kind = DownloadKind.mp4;
    final MediaItem storedItem =
        availableEpisodeLimit != null && availableEpisodeLimit > 0
        ? item.copyWith(
            externalIds: <String, String>{
              ...item.externalIds,
              downloadAvailableEpisodeLimitKey: availableEpisodeLimit
                  .toString(),
            },
          )
        : item;

    final String relDir = _store.relDirFor(
      mediaId: item.id,
      addonId: source.addonId,
      seasonNumber: seasonNumber,
      episodeNumber: episode.number,
      streamPreference: streamPreference,
    );
    final DateTime now = DateTime.now();
    final DownloadedEpisode record = DownloadedEpisode(
      id: id,
      mediaId: item.id,
      media: storedItem,
      addonId: source.addonId,
      addonName: addonName,
      episodeHref: episode.href,
      episodeNumber: episode.number,
      seasonNumber: seasonNumber,
      episodeTitle: episode.title,
      episodeImage: episode.image,
      qualityLabel: '',
      kind: kind,
      relDir: relDir,
      videoFileName: kind == DownloadKind.mp4 ? 'video.mp4' : 'index.m3u8',
      streamPreference: streamPreference,
      episodeData: _episodeToMap(episode, source: source),
      openingStart: episode.openingStart,
      openingEnd: episode.openingEnd,
      endingStart: episode.endingStart,
      endingEnd: episode.endingEnd,
      status: DownloadStatus.queued,
      createdAt: now,
      updatedAt: now,
    );
    state = <DownloadedEpisode>[...state, record];
    await _persist();
    unawaited(_pump());
    return true;
  }

  Future<void> pauseResume(String id) async {
    final DownloadedEpisode? e = _byId(id);
    if (e == null) return;
    if (e.status == DownloadStatus.downloading ||
        e.status == DownloadStatus.queued) {
      _tokens[id]?.cancel('paused');
      _updateById(
        id,
        (DownloadedEpisode x) => x.copyWith(status: DownloadStatus.paused),
      );
      await _persist();
    } else if (e.status == DownloadStatus.paused ||
        e.status == DownloadStatus.failed) {
      _updateById(
        id,
        (DownloadedEpisode x) =>
            x.copyWith(status: DownloadStatus.queued, clearError: true),
      );
      await _persist();
      unawaited(_pump());
    }
  }

  bool _hasDownloadTarget({
    required String mediaId,
    required String addonId,
    required LegacyJsEpisode episode,
    required int seasonNumber,
    required DownloadStreamPreference streamPreference,
  }) {
    final String normalizedHref = normalizeDownloadedEpisodeHref(episode.href);
    return state.any((DownloadedEpisode existing) {
      if (existing.mediaId != mediaId || existing.addonId != addonId) {
        return false;
      }
      final bool sameEpisode =
          existing.seasonNumber == seasonNumber &&
          existing.episodeNumber == episode.number &&
          normalizeDownloadedEpisodeHref(existing.episodeHref) ==
              normalizedHref;
      return sameEpisode &&
          sameDownloadedStreamVariant(
            existing.streamPreference,
            streamPreference,
          );
    });
  }

  Future<void> retry(String id) => pauseResume(id);

  Future<void> delete(String id) async {
    final DownloadedEpisode? e = _byId(id);
    if (e == null) return;
    _tokens[id]?.cancel('deleted');
    state = state
        .where((DownloadedEpisode x) => x.id != id)
        .toList(growable: false);
    await _store.deleteEpisodeFiles(e);
    await _persist();
  }

  Future<void> deleteTitle(String mediaId) async {
    final List<DownloadedEpisode> toDelete = state
        .where((DownloadedEpisode e) => e.mediaId == mediaId)
        .toList(growable: false);
    for (final DownloadedEpisode e in toDelete) {
      _tokens[e.id]?.cancel('deleted');
    }
    state = state
        .where((DownloadedEpisode e) => e.mediaId != mediaId)
        .toList(growable: false);
    for (final DownloadedEpisode e in toDelete) {
      await _store.deleteEpisodeFiles(e);
    }
    await _persist();
  }

  Future<void> deleteAll() async {
    for (final CancelToken token in _tokens.values) {
      token.cancel('deleted');
    }
    _tokens.clear();
    state = const <DownloadedEpisode>[];
    await _store.deleteAll();
    await _persist();
  }

  // Queue runner

  Future<void> _pump() async {
    if (_pumping || _closing) return;
    _pumping = true;
    try {
      while (!_closing) {
        DownloadedEpisode? next;
        for (final DownloadedEpisode e in state) {
          if (e.status == DownloadStatus.queued) {
            next = e;
            break;
          }
        }
        if (next == null) break;
        await _process(next);
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _process(DownloadedEpisode item) async {
    final CancelToken token = CancelToken();
    _tokens[item.id] = token;
    _updateById(
      item.id,
      (DownloadedEpisode e) =>
          e.copyWith(status: DownloadStatus.downloading, clearError: true),
    );
    await _persist();

    try {
      final String rootPath = _rootPath ??= await _store.rootPath();
      if (item.addonId.startsWith('network:')) {
        if (item.kind == DownloadKind.manga) {
          await _processAddonChapter(item, token, rootPath);
        } else {
          await _processAddon(item, token, rootPath);
        }
        return;
      }
      final LegacyJsInstalledAddon? addon = ref
          .read(legacyJsAddonsProvider)
          .byId(item.addonId);
      if (addon == null) {
        throw Exception('Module “${item.addonName}” is not installed.');
      }

      LegacyJsEpisode episode = _episodeFromMap(item.episodeData, item);
      LegacyJsSearchResult? source = _sourceFromEpisodeMap(item.episodeData);
      LegacyJsResolvedStreams streams = await ref
          .read(legacyJsRuntimeProvider)
          .extractStreams(
            addon: addon,
            episode: episode,
            voiceover: _downloadVoiceover(item.streamPreference),
          );
      if (token.isCancelled) throw const DownloadCancelledException();

      NormalizedStreamBundle bundle = parseLegacyJsStreamBundle(
        streams,
        streamType: addon.manifest.streamType,
      );
      List<DownloadStreamCandidate> candidates = buildDownloadStreamCandidates(
        bundle,
        item.streamPreference,
      );
      final DownloadedEpisode current = _byId(item.id) ?? item;
      final dir = await _store.ensureEpisodeDir(rootPath, current);

      void onPlaylistParsed(int total) {
        _updateById(
          item.id,
          (DownloadedEpisode e) => e.copyWith(totalSegments: total),
        );
      }

      void onSegmentProgress(int done, int total, int bytes) {
        _updateById(
          item.id,
          (DownloadedEpisode e) => e.copyWith(
            doneSegments: done,
            totalSegments: total,
            receivedBytes: bytes,
          ),
        );
        _schedulePersist();
      }

      DownloadStreamCandidate? pick;
      Object? lastCandidateError;
      final List<Object> candidateErrors = <Object>[];
      final Set<String> attemptedUrls = <String>{};
      for (
        int resolutionRound = 0;
        resolutionRound < 2 && pick == null;
        resolutionRound += 1
      ) {
        for (int index = 0; index < candidates.length; index += 1) {
          final DownloadStreamCandidate candidate = candidates[index];
          attemptedUrls.add(candidate.url);
          try {
            await _engine.prepareMediaAttempt(
              dirPath: dir.path,
              // The marker is hashed by DownloadEngine. Including the resolved
              // URL prevents partial files from an expired descriptor being
              // mixed with segments returned by its refreshed replacement.
              candidateKey: stableDownloadCandidateKey(candidate),
            );
            final DownloadKind? kind = await _engine.sniffKind(
              url: candidate.url,
              headers: candidate.headers,
              streamTypeHint: bundle.streamType,
              cancelToken: token,
            );
            if (kind == null) {
              throw const DownloadUnsupportedException(
                'This stream format cannot be downloaded.',
              );
            }
            final String videoFileName = kind == DownloadKind.mp4
                ? 'video.mp4'
                : 'index.m3u8';
            _updateById(
              item.id,
              (DownloadedEpisode e) => e.copyWith(
                kind: kind,
                qualityLabel: candidate.qualityLabel,
                videoFileName: videoFileName,
                totalBytes: 0,
                receivedBytes: 0,
                totalSegments: 0,
                doneSegments: 0,
              ),
            );
            debugPrint(
              '[Download] episode=${item.displayNumber} '
              'resolution=${resolutionRound + 1}/2 '
              'attempt=${index + 1}/${candidates.length} kind=${kind.name}',
            );

            switch (kind) {
              case DownloadKind.mp4:
                await _engine.downloadFile(
                  url: candidate.url,
                  headers: candidate.headers,
                  dirPath: dir.path,
                  fileName: videoFileName,
                  cancelToken: token,
                  onProgress: (int received, int total) {
                    _updateById(
                      item.id,
                      (DownloadedEpisode e) => e.copyWith(
                        receivedBytes: received,
                        totalBytes: total,
                      ),
                    );
                    _schedulePersist();
                  },
                );
              case DownloadKind.hls:
                await _engine.downloadHls(
                  playlistUrl: candidate.url,
                  headers: candidate.headers,
                  dirPath: dir.path,
                  cancelToken: token,
                  onPlaylistParsed: onPlaylistParsed,
                  onProgress: onSegmentProgress,
                );
              case DownloadKind.dash:
                await _engine.downloadDash(
                  manifestUrl: candidate.url,
                  headers: candidate.headers,
                  dirPath: dir.path,
                  cancelToken: token,
                  onPlaylistParsed: onPlaylistParsed,
                  onProgress: onSegmentProgress,
                );
              case DownloadKind.manga:
                throw const DownloadUnsupportedException(
                  'This video source cannot return manga.',
                );
            }
            pick = candidate;
            break;
          } on DownloadCancelledException {
            rethrow;
          } on Object catch (error) {
            lastCandidateError = error;
            candidateErrors.add(error);
            if (kDebugMode) {
              debugPrint(
                '[Download] media attempt ${index + 1}/${candidates.length} '
                'failed: $error',
              );
            }
          }
        }

        if (pick != null || resolutionRound > 0) break;
        final bool descriptorMayBeStale =
            candidates.isEmpty || candidateErrors.any(_isStaleStreamFailure);
        if (!descriptorMayBeStale) break;

        final ({LegacyJsEpisode episode, LegacyJsSearchResult source})?
        refreshed = await _refreshDownloadEpisode(
          item: item,
          addon: addon,
          savedSource: source,
          cancelToken: token,
        );
        if (refreshed == null) break;
        if (token.isCancelled) throw const DownloadCancelledException();

        streams = await ref
            .read(legacyJsRuntimeProvider)
            .extractStreams(
              addon: addon,
              episode: refreshed.episode,
              voiceover: _downloadVoiceover(item.streamPreference),
            );
        if (token.isCancelled) throw const DownloadCancelledException();
        final NormalizedStreamBundle refreshedBundle =
            parseLegacyJsStreamBundle(
              streams,
              streamType: addon.manifest.streamType,
            );
        final List<DownloadStreamCandidate> parsedRefreshedCandidates =
            buildDownloadStreamCandidates(
              refreshedBundle,
              item.streamPreference,
            );
        final Map<String, String> descriptorReplacements =
            parsedRefreshedCandidates.isEmpty
            ? const <String, String>{}
            : await _engine.discoverMediaUrlReplacements(
                descriptorUrl: refreshed.source.href,
                failedMediaUrls: parsedRefreshedCandidates.map(
                  (DownloadStreamCandidate candidate) => candidate.url,
                ),
                headers: parsedRefreshedCandidates.first.headers,
                cancelToken: token,
              );
        if (descriptorReplacements.isNotEmpty && kDebugMode) {
          debugPrint(
            '[Download] recovered ${descriptorReplacements.length} current '
            'media URL(s) from the refreshed source descriptor.',
          );
        }
        final List<DownloadStreamCandidate> refreshedCandidates =
            parsedRefreshedCandidates
                .map(
                  (
                    DownloadStreamCandidate candidate,
                  ) => DownloadStreamCandidate(
                    key: candidate.key,
                    url: descriptorReplacements[candidate.url] ?? candidate.url,
                    headers: candidate.headers,
                    qualityLabel: candidate.qualityLabel,
                  ),
                )
                .toList(growable: false);
        if (refreshedCandidates.isEmpty ||
            refreshedCandidates.every(
              (DownloadStreamCandidate candidate) =>
                  attemptedUrls.contains(candidate.url),
            )) {
          if (kDebugMode) {
            debugPrint(
              '[Download] descriptor refresh returned no new media URLs; '
              'stopping without repeating failed requests.',
            );
          }
          break;
        }

        episode = refreshed.episode;
        source = refreshed.source;
        bundle = refreshedBundle;
        candidates = refreshedCandidates;
        _updateById(
          item.id,
          (DownloadedEpisode e) =>
              e.copyWith(episodeData: _episodeToMap(episode, source: source)),
        );
        await _persist();
        debugPrint(
          '[Download] refreshed the episode descriptor after terminal '
          'stream responses; retrying newly resolved qualities.',
        );
      }
      if (pick == null) {
        if (candidates.isEmpty && item.streamPreference.isEmpty) {
          throw const DownloadUnsupportedException(
            "This module's stream can't be downloaded directly "
            '(in-app playback only). Try a different module.',
          );
        }
        if (candidates.isEmpty) {
          throw const DownloadUnsupportedException(
            'Selected stream is not available for this episode. '
            'Choose another stream.',
          );
        }
        throw DownloadUnsupportedException(
          'All available stream qualities failed. '
          '${lastCandidateError ?? 'No compatible media was returned.'}',
        );
      }
      if (token.isCancelled) throw const DownloadCancelledException();

      _updateById(
        item.id,
        (episode) => episode.copyWith(
          status: DownloadStatus.completed,
          clearError: true,
        ),
      );
      await _persist();

      final DownloadedEpisode artworkSource = _byId(item.id) ?? current;
      final DownloadedEpisode artworkUpdated = await _cacheArtwork(
        artworkSource,
        dirPath: dir.path,
        headers: pick.headers,
        cancelToken: token,
      );
      if (_artworkChanged(artworkSource, artworkUpdated)) {
        if (!token.isCancelled) {
          _updateById(item.id, (_) => artworkUpdated);
        }
        _schedulePersist();
      }

      final List<DownloadedSubtitle> subs = <DownloadedSubtitle>[];
      for (final NormalizedSubtitle s in bundle.subtitles) {
        if (token.isCancelled) break;
        final DownloadedSubtitle? d = await _engine.downloadSubtitle(
          url: s.url,
          language: s.language,
          label: s.label,
          headers: s.headers.isNotEmpty ? s.headers : pick.headers,
          dirPath: dir.path,
          cancelToken: token,
        );
        if (d != null) subs.add(d);
      }

      if (!token.isCancelled) {
        _updateById(item.id, (episode) => episode.copyWith(subtitles: subs));
      }
    } on DownloadCancelledException {
      final DownloadedEpisode? e = _byId(item.id);
      if (e != null && e.status == DownloadStatus.downloading) {
        _updateById(
          item.id,
          (DownloadedEpisode x) => x.copyWith(status: DownloadStatus.paused),
        );
      }
    } catch (error) {
      final bool isNetworkAddon = item.addonId.startsWith('network:');
      if (isNetworkAddon && token.isCancelled) return;
      if (!isNetworkAddon) debugPrint('Download failed (${item.id}): $error');
      _updateById(
        item.id,
        (DownloadedEpisode e) => e.isComplete
            ? e
            : e.copyWith(
                status: DownloadStatus.failed,
                error:
                    error is DioException &&
                        error.type == DioExceptionType.badCertificate
                    ? 'The media server certificate could not be verified.'
                    : isNetworkAddon &&
                          error is! DownloadUnsupportedException &&
                          error is! AddonException
                    ? 'Addon download failed. Check the source and retry.'
                    : error.toString(),
              ),
      );
    } finally {
      _tokens.remove(item.id);
      if (item.addonId.startsWith('network:') &&
          ref.mounted &&
          _byId(item.id) == null) {
        await _store.deleteEpisodeFiles(item);
      }
      await _persist();
    }
  }

  Future<void> _processAddon(
    DownloadedEpisode item,
    CancelToken token,
    String root,
  ) async {
    final data = item.episodeData['networkSource'];
    final target = data is Map<String, Object?>
        ? parseAddonDownloadTarget(data)
        : null;
    if (target == null || item.addonId != 'network:${target.addonKey}') {
      throw const DownloadUnsupportedException(
        'This queued addon source is invalid.',
      );
    }
    final cancellation = AddonCancellation();
    unawaited(token.whenCancel.then((_) => cancellation.cancel()));
    final addons = await ref.read(universalAddonsProvider.future);
    final companion = await ref.read(addonTorrentCompanionProvider.future);
    final playback = AddonPlayback(
      ref.read(addonProtocolProvider),
      addons,
      cancellation,
      torrentCompanion: companion,
      policy: ref.read(metadataContentPolicyProvider),
    );
    final server = await playback.resolveDownload(target);
    if (token.isCancelled) throw const DownloadCancelledException();
    final access = server?.addonMedia;
    if (access == null) {
      throw const DownloadUnsupportedException(
        'The exact addon source is unavailable. Reopen the title to select a current source.',
      );
    }
    final session = await access.open(
      cancellation: cancellation,
      offline: true,
    );
    final guarded = DownloadEngine.guardedAddon(session.uri);
    try {
      final kind = await guarded.inspectGuardedMedia(session.uri, token);
      if (token.isCancelled) throw const DownloadCancelledException();
      final dir = await _store.ensureEpisodeDir(root, item);
      await _engine.prepareMediaAttempt(
        dirPath: dir.path,
        candidateKey: target.sourceId,
      );
      final fileName = kind == DownloadKind.mp4 ? 'video.mp4' : 'index.m3u8';
      _updateById(
        item.id,
        (entry) => entry.copyWith(
          kind: kind,
          videoFileName: fileName,
          totalBytes: 0,
          receivedBytes: 0,
          totalSegments: 0,
          doneSegments: 0,
        ),
      );
      if (kind == DownloadKind.mp4) {
        await guarded.downloadFile(
          url: session.uri.toString(),
          headers: const {},
          dirPath: dir.path,
          fileName: fileName,
          cancelToken: token,
          requireStrongValidator: true,
          onProgress: (received, total) {
            _updateById(
              item.id,
              (entry) =>
                  entry.copyWith(receivedBytes: received, totalBytes: total),
            );
            _schedulePersist();
          },
        );
      } else {
        await guarded.downloadHls(
          playlistUrl: session.uri.toString(),
          headers: const {},
          dirPath: dir.path,
          cancelToken: token,
          onPlaylistParsed: (total) {
            _updateById(
              item.id,
              (entry) => entry.copyWith(totalSegments: total),
            );
          },
          onProgress: (done, total, bytes) {
            _updateById(
              item.id,
              (entry) => entry.copyWith(
                doneSegments: done,
                totalSegments: total,
                receivedBytes: bytes,
              ),
            );
            _schedulePersist();
          },
        );
      }
      if (token.isCancelled) throw const DownloadCancelledException();
      final subtitles = <DownloadedSubtitle>[];
      for (final track in server!.subtitles.take(8)) {
        if (token.isCancelled) throw const DownloadCancelledException();
        final read = track.readText;
        if (read == null) continue;
        try {
          final text = await read();
          if (token.isCancelled) throw const DownloadCancelledException();
          final subtitle = await guarded.saveAddonSubtitle(
            dir.path,
            subtitles.length,
            track.language,
            track.label,
            text,
          );
          if (subtitle != null) subtitles.add(subtitle);
        } on AddonException {
          // An unavailable optional subtitle does not invalidate the video.
        }
      }
      _updateById(
        item.id,
        (entry) => entry.copyWith(
          status: DownloadStatus.completed,
          subtitles: subtitles,
          clearError: true,
        ),
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const DownloadCancelledException();
      rethrow;
    } finally {
      guarded.close();
      await session.close();
    }
  }

  Future<void> _processAddonChapter(
    DownloadedEpisode item,
    CancelToken token,
    String root,
  ) async {
    final id = item.episodeData['networkTitle'];
    final chapter = item.episodeData['networkChapter'];
    final type = item.episodeData['networkType'];
    if (!DistributionProfile.current.allowsAddonDownloads ||
        id is! String ||
        !downloadableAddonId(id) ||
        chapter is! String ||
        !downloadableAddonId(chapter) ||
        type is! String ||
        !const {'manga', 'manhwa', 'manhua'}.contains(type)) {
      throw const DownloadUnsupportedException(
        'This queued chapter is invalid.',
      );
    }
    final addons = await ref.read(universalAddonsProvider.future);
    final addon = addons
        .where(
          (a) =>
              a.enabled &&
              'network:${a.key}' == item.addonId &&
              a.capabilities?.versions['reader'] == 1,
        )
        .firstOrNull;
    if (addon == null) {
      throw const DownloadUnsupportedException(
        'The reader addon is unavailable.',
      );
    }
    final cancellation = AddonCancellation();
    unawaited(token.whenCancel.then((_) => cancellation.cancel()));
    void check() {
      if (token.isCancelled) throw const DownloadCancelledException();
    }

    final protocol = ref.read(addonProtocolProvider);
    final policy = ref.read(metadataContentPolicyProvider);
    final library = AddonLibrary(
      protocol,
      addon,
      cancellation,
      policy: AddonContentPolicy.fromPolicy(policy),
    );
    final preview = AddonMedia({
      'id': id,
      'type': type,
      'name': item.media.title,
    }, expectedType: type);
    try {
      final title = await library.metadata(
        preview,
        extended: true,
        refresh: true,
      );
      final chapters = addonObjects(
        (await library.resource(
          'chapters',
          type,
          id,
          extended: true,
          refresh: true,
        ))['chapters'],
      );
      final matches = chapters
          .where((row) => row['id'] == chapter)
          .toList(growable: false);
      if (matches.length != 1 ||
          !policy.distribution.allowsAddonDownloadClaim(
            sourceAllows: matches.single['downloadAllowed'] == true,
            sourceDenies: matches.single['downloadAllowed'] == false,
          ) ||
          !library.allows([
            title.rating,
            AddonContentPolicy.rating(matches.single['classification']),
          ])) {
        throw const DownloadUnsupportedException(
          'The addon does not offer this chapter for download.',
        );
      }
      // A batch can include chapters with different ratings. Preserve the
      // source's current chapter and page labels for offline policy checks.
      final ratings = <String>{
        ...?item.media.externalIds['addon_source_ratings']?.split(','),
        if (addon.rating != AddonRating.unknown) addon.rating.name,
        title.rating.name,
        AddonContentPolicy.rating(matches.single['classification']).name,
      };
      final pages = await addonChapterPages(
        library,
        title,
        chapter,
        refresh: true,
        onClassifications: (labels) =>
            ratings.addAll(labels.map((label) => label.name)),
      );
      check();
      final portable = portableChapterNumber(matches.single, chapters);
      final translation = readerTranslation(
        matches.single['language'],
        matches.single['translation'],
      );
      _updateById(
        item.id,
        (entry) => entry.copyWith(
          episodeData: {
            ...Map.of(entry.episodeData)
              ..remove('portableChapter')
              ..remove('networkVolume')
              ..remove('networkLanguage')
              ..remove('networkTranslation'),
            'portableChapter': ?portable,
            'networkVolume': ?positiveChapterNumber(matches.single['volume']),
            if (translation.language.isNotEmpty)
              'networkLanguage': translation.language,
            if (translation.team.isNotEmpty)
              'networkTranslation': translation.team,
          },
          media: entry.media.copyWith(
            externalIds: {
              ...entry.media.externalIds,
              'addon_source_ratings': ratings.join(','),
            },
          ),
        ),
      );
      final dir = await _store.ensureEpisodeDir(root, item);
      await DownloadedChapter.save(
        directory: dir.path,
        pageCount: pages.length,
        rtl: title.direction == 'rtl',
        loadPage: (index) => protocol.transport.image(
          pages[index],
          allowLocal: addon.permitsLocal(pages[index]),
          cancellation: cancellation,
        ),
        checkCancelled: check,
        onProgress: (done, bytes) {
          _updateById(
            item.id,
            (entry) => entry.copyWith(
              doneSegments: done,
              totalSegments: pages.length,
              receivedBytes: bytes,
            ),
          );
          _schedulePersist();
        },
      );
      check();
      _updateById(
        item.id,
        (entry) =>
            entry.copyWith(status: DownloadStatus.completed, clearError: true),
      );
    } on AddonException {
      check();
      rethrow;
    }
  }

  bool _isStaleStreamFailure(Object error) {
    if (error is! DioException || error.type != DioExceptionType.badResponse) {
      return false;
    }
    return switch (error.response?.statusCode) {
      400 || 401 || 403 || 404 || 410 => true,
      _ => false,
    };
  }

  String? _downloadVoiceover(DownloadStreamPreference preference) {
    final String voiceover = preference.voiceoverId.trim();
    return voiceover.isEmpty ? null : voiceover;
  }

  Future<({LegacyJsEpisode episode, LegacyJsSearchResult source})?>
  _refreshDownloadEpisode({
    required DownloadedEpisode item,
    required LegacyJsInstalledAddon addon,
    required LegacyJsSearchResult? savedSource,
    required CancelToken cancelToken,
  }) async {
    final runtime = ref.read(legacyJsRuntimeProvider);

    Future<LegacyJsEpisode?> episodeFor(LegacyJsSearchResult result) async {
      if (cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      try {
        final List<LegacyJsEpisode> episodes = await runtime.extractEpisodes(
          addon: addon,
          result: result,
        );
        return _matchingDownloadEpisode(episodes, item);
      } on Object catch (error) {
        if (cancelToken.isCancelled) {
          throw const DownloadCancelledException();
        }
        if (kDebugMode) {
          debugPrint('[Download] episode descriptor refresh failed: $error');
        }
        return null;
      }
    }

    // New queue records retain the stable search result separately from the
    // episode descriptor. Re-extracting its episode list is the cheapest and
    // most accurate way to replace embedded, short-lived media data.
    if (savedSource != null) {
      final LegacyJsEpisode? refreshed = await episodeFor(savedSource);
      if (refreshed != null) {
        return (episode: refreshed, source: savedSource);
      }
    }

    // Older persisted records do not contain their search result. Re-discover
    // it generically from the stored media titles, then match the same season
    // and episode number. No server or host knowledge is involved.
    final Set<String> titles = <String>{};
    void addTitle(String value) {
      final String title = value.trim();
      if (title.isNotEmpty) titles.add(title);
    }

    addTitle(savedSource?.query ?? '');
    addTitle(savedSource?.title ?? '');
    addTitle(item.media.title);
    addTitle(item.media.originalTitle);
    for (final String alias in item.media.aliases) {
      addTitle(alias);
    }
    addTitle(item.media.externalIds[LegacyJsNames.seasonName] ?? '');
    addTitle(item.media.externalIds[LegacyJsNames.seasonOriginalName] ?? '');
    for (final String alias
        in (item.media.externalIds[LegacyJsNames.seasonAliases] ?? '').split(
          '\n',
        )) {
      addTitle(alias);
    }
    if (titles.isEmpty) return null;

    final List<String> configuredLanguages = ref.read(
      legacyJsSourceLanguagesProvider,
    );
    final List<String> languages = configuredLanguages.isEmpty
        ? LegacyJsSearchLanguage.defaultPriority
        : configuredLanguages;
    final List<LegacyJsTitleVariant> variants = <LegacyJsTitleVariant>[
      for (final String language in languages)
        for (final String title in titles)
          LegacyJsTitleVariant(
            languageCode: language,
            title: title,
            source: 'download-refresh',
          ),
    ];
    final Map<String, LegacyJsSearchResult> results =
        <String, LegacyJsSearchResult>{};
    for (final String query in titles.take(6)) {
      if (cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      try {
        final List<LegacyJsSearchResult> found = await runtime.searchResults(
          addon: addon,
          keyword: query,
          languageCode: languages.first,
          titleVariants: variants,
          shouldCancel: () => cancelToken.isCancelled,
        );
        for (final LegacyJsSearchResult result in found) {
          final LegacyJsSearchResult? previous = results[result.href];
          if (previous == null || result.score > previous.score) {
            results[result.href] = result;
          }
        }
      } on Object catch (error) {
        if (cancelToken.isCancelled) {
          throw const DownloadCancelledException();
        }
        if (kDebugMode) {
          debugPrint('[Download] source refresh search failed: $error');
        }
      }
    }

    final List<LegacyJsSearchResult> ordered = results.values.toList()
      ..sort(
        (LegacyJsSearchResult a, LegacyJsSearchResult b) =>
            b.score.compareTo(a.score),
      );
    for (final LegacyJsSearchResult result in ordered.take(6)) {
      final LegacyJsEpisode? refreshed = await episodeFor(result);
      if (refreshed != null) {
        return (episode: refreshed, source: result);
      }
    }
    return null;
  }

  LegacyJsEpisode? _matchingDownloadEpisode(
    List<LegacyJsEpisode> episodes,
    DownloadedEpisode item,
  ) {
    final List<LegacyJsEpisode> numbered = episodes
        .where(
          (LegacyJsEpisode episode) =>
              (episode.number - item.episodeNumber).abs() < 0.001,
        )
        .toList(growable: false);
    if (numbered.isEmpty) return null;
    if (item.seasonNumber > 0) {
      for (final LegacyJsEpisode episode in numbered) {
        if (episode.season == item.seasonNumber) return episode;
      }
    }
    return numbered.first;
  }

  // Helpers

  Future<void> _cacheMissingArtworkForCompletedDownloads() async {
    final String rootPath = _rootPath ??= await _store.rootPath();
    bool changed = false;
    for (final DownloadedEpisode snapshot in List<DownloadedEpisode>.from(
      state,
    )) {
      final DownloadedEpisode? current = _byId(snapshot.id);
      if (current == null ||
          !current.isComplete ||
          !_needsArtworkCache(current)) {
        continue;
      }

      final CancelToken token = CancelToken();
      final dir = await _store.ensureEpisodeDir(rootPath, current);
      final DownloadedEpisode updated = await _cacheArtwork(
        current,
        dirPath: dir.path,
        headers: const <String, String>{},
        cancelToken: token,
      );
      if (!_artworkChanged(current, updated)) continue;
      _updateById(current.id, (_) => updated);
      changed = true;
    }
    if (changed) {
      await _persist();
    }
  }

  Future<DownloadedEpisode> _cacheArtwork(
    DownloadedEpisode episode, {
    required String dirPath,
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    String mediaPosterFileName = episode.mediaPosterFileName;
    String mediaBackdropFileName = episode.mediaBackdropFileName;
    String episodeImageFileName = episode.episodeImageFileName;

    if (mediaPosterFileName.isEmpty) {
      mediaPosterFileName =
          await _downloadFirstArtwork(
            urls: <String>[episode.media.posterUrl],
            fileNamePrefix: 'poster',
            headers: headers,
            dirPath: dirPath,
            cancelToken: cancelToken,
          ) ??
          '';
    }

    if (mediaBackdropFileName.isEmpty) {
      mediaBackdropFileName =
          await _downloadFirstArtwork(
            urls: <String>[episode.media.backdropUrl],
            fileNamePrefix: 'backdrop',
            headers: headers,
            dirPath: dirPath,
            cancelToken: cancelToken,
          ) ??
          '';
    }

    if (episodeImageFileName.isEmpty) {
      episodeImageFileName =
          await _downloadFirstArtwork(
            urls: _episodeArtworkSources(episode),
            fileNamePrefix: 'episode',
            headers: headers,
            dirPath: dirPath,
            cancelToken: cancelToken,
          ) ??
          '';
    }

    return episode.copyWith(
      mediaPosterFileName: mediaPosterFileName,
      mediaBackdropFileName: mediaBackdropFileName,
      episodeImageFileName: episodeImageFileName,
    );
  }

  Future<String?> _downloadFirstArtwork({
    required List<String> urls,
    required String fileNamePrefix,
    required Map<String, String> headers,
    required String dirPath,
    required CancelToken cancelToken,
  }) async {
    for (final String url in urls) {
      if (!_isHttpUrl(url)) continue;
      final String? fileName = await _engine.downloadImage(
        url: url,
        fileNamePrefix: fileNamePrefix,
        headers: headers,
        dirPath: dirPath,
        cancelToken: cancelToken,
      );
      if (fileName != null && fileName.isNotEmpty) return fileName;
    }
    return null;
  }

  List<String> _episodeArtworkSources(DownloadedEpisode episode) {
    return <String>[
      _episodeDataString(episode, 'metadataImage'),
      episode.episodeImage,
      episode.media.backdropUrl,
      episode.media.posterUrl,
    ];
  }

  bool _needsArtworkCache(DownloadedEpisode episode) {
    return (episode.mediaPosterFileName.isEmpty &&
            _isHttpUrl(episode.media.posterUrl)) ||
        (episode.mediaBackdropFileName.isEmpty &&
            _isHttpUrl(episode.media.backdropUrl)) ||
        (episode.episodeImageFileName.isEmpty &&
            _episodeArtworkSources(episode).any(_isHttpUrl));
  }

  bool _artworkChanged(DownloadedEpisode before, DownloadedEpisode after) {
    return before.mediaPosterFileName != after.mediaPosterFileName ||
        before.mediaBackdropFileName != after.mediaBackdropFileName ||
        before.episodeImageFileName != after.episodeImageFileName;
  }

  String _episodeDataString(DownloadedEpisode episode, String key) {
    final Object? value = episode.episodeData[key];
    return value is String ? value.trim() : '';
  }

  void _updateById(
    String id,
    DownloadedEpisode Function(DownloadedEpisode) transform,
  ) {
    bool changed = false;
    final List<DownloadedEpisode> next = <DownloadedEpisode>[];
    for (final DownloadedEpisode e in state) {
      if (e.id == id) {
        next.add(transform(e));
        changed = true;
      } else {
        next.add(e);
      }
    }
    if (changed) state = next;
  }

  Future<void> prepareForExit() async {
    _closing = true;
    final pendingWrite = _persistTimer != null;
    _persistTimer?.cancel();
    _persistTimer = null;
    final active = _tokens.isNotEmpty;
    final snapshot = state;
    for (final token in _tokens.values) {
      token.cancel('MiruShin is closing.');
    }
    await _initFuture;
    await _registryWrite;
    if (!active && !pendingWrite) return;
    // Snapshot before the cancelled transfer can mark itself paused.
    // The next launch already re-queues entries that were downloading.
    await _saveRegistry(snapshot);
  }

  void _schedulePersist() {
    if (_closing) return;
    _persistTimer ??= Timer(const Duration(seconds: 2), () {
      _persistTimer = null;
      unawaited(_persist());
    });
  }

  Future<void> _persist() async {
    if (_closing) return;
    _persistTimer?.cancel();
    _persistTimer = null;
    await (_registryWrite = _saveRegistry(state));
  }

  Future<void> _saveRegistry(List<DownloadedEpisode> entries) async {
    try {
      await _store.save(entries);
    } on Object catch (error) {
      debugPrint('Could not save downloads (${error.runtimeType}).');
    }
  }

  bool _isHttpUrl(String url) {
    final Uri? uri = Uri.tryParse(url.trim());
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  Map<String, dynamic> _episodeToMap(
    LegacyJsEpisode e, {
    LegacyJsSearchResult? source,
  }) => <String, dynamic>{
    'number': e.number,
    'href': e.href,
    'title': e.title,
    'image': e.image,
    'description': e.description,
    'duration': e.duration,
    if (e.openingStart != null) 'openingStart': e.openingStart,
    if (e.openingEnd != null) 'openingEnd': e.openingEnd,
    if (e.endingStart != null) 'endingStart': e.endingStart,
    if (e.endingEnd != null) 'endingEnd': e.endingEnd,
    'metadataTitle': e.metadataTitle,
    'metadataImage': e.metadataImage,
    'tvdbTitle': e.tvdbTitle,
    'raw': e.raw,
    if (source != null) '_downloadSource': _searchResultToMap(source),
  };

  Map<String, dynamic> _searchResultToMap(LegacyJsSearchResult result) =>
      <String, dynamic>{
        'addonId': result.addonId,
        'addonName': result.addonName,
        'title': result.title,
        'image': result.image,
        'href': result.href,
        'languageCode': result.languageCode,
        'query': result.query,
        'score': result.score,
        'raw': result.raw,
      };

  LegacyJsSearchResult? _sourceFromEpisodeMap(
    Map<String, dynamic> episodeData,
  ) {
    final Object? rawSource = episodeData['_downloadSource'];
    if (rawSource is! Map) return null;
    final Map<String, dynamic> source = rawSource.cast<String, dynamic>();
    final String href = source['href'] as String? ?? '';
    if (href.trim().isEmpty) return null;
    return LegacyJsSearchResult(
      addonId: source['addonId'] as String? ?? '',
      addonName: source['addonName'] as String? ?? '',
      title: source['title'] as String? ?? '',
      image: source['image'] as String? ?? '',
      href: href,
      languageCode: source['languageCode'] as String? ?? '',
      query: source['query'] as String? ?? '',
      score: (source['score'] as num?)?.toDouble() ?? 0,
      raw:
          (source['raw'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
    );
  }

  LegacyJsEpisode _episodeFromMap(
    Map<String, dynamic> m,
    DownloadedEpisode fb,
  ) {
    if (m.isEmpty) {
      return LegacyJsEpisode(
        number: fb.episodeNumber,
        href: fb.episodeHref,
        title: fb.episodeTitle,
        image: fb.episodeImage,
        description: '',
        duration: '',
      );
    }
    return LegacyJsEpisode(
      number: (m['number'] as num?)?.toDouble() ?? fb.episodeNumber,
      href: m['href'] as String? ?? fb.episodeHref,
      title: m['title'] as String? ?? fb.episodeTitle,
      image: m['image'] as String? ?? fb.episodeImage,
      description: m['description'] as String? ?? '',
      duration: m['duration'] as String? ?? '',
      openingStart: (m['openingStart'] as num?)?.toInt(),
      openingEnd: (m['openingEnd'] as num?)?.toInt(),
      endingStart: (m['endingStart'] as num?)?.toInt(),
      endingEnd: (m['endingEnd'] as num?)?.toInt(),
      metadataTitle: m['metadataTitle'] as String? ?? '',
      metadataImage: m['metadataImage'] as String? ?? '',
      tvdbTitle: m['tvdbTitle'] as String? ?? '',
      raw:
          (m['raw'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
    );
  }
}
