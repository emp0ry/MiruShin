import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../../core/content/content_safety_policy.dart';
import '../../../shared/models/media_item.dart';
import '../../player/domain/player_models.dart';
import '../../player/domain/video_segments.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_download_target.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';
import 'addon_capabilities.dart';
import 'universal_addons.dart';

class AddonEpisode {
  const AddonEpisode(this.id, this.title, this.season, this.number, this.data);

  final String id;
  final String title;
  final int season;
  final int number;
  final AddonJson data;

  // Raw protocol IDs stay at the network boundary. The player persists and
  // logs the opaque local selection ID.
  String get selectionId => sha256.convert(utf8.encode(id)).toString();

  static List<AddonEpisode> fromMedia(AddonMedia media) {
    if (!isAddonVideoType(media.type)) return const [];
    if (media.videos.isEmpty &&
        (media.type == 'movie' ||
            media.type == 'tv' ||
            media.type == 'channel')) {
      return [AddonEpisode(media.id, media.title, 1, 1, const {})];
    }
    return [
      for (final (int index, AddonJson video) in media.videos.indexed)
        if (addonText(video['id']) case final String id
            when safeAddonRouteValue(id))
          AddonEpisode(
            media.type == 'tv' ? media.id : id,
            addonText(video['title']) ?? 'Episode ${index + 1}',
            video['season'] is int ? video['season']! as int : 1,
            video['episode'] is int ? video['episode']! as int : index + 1,
            video,
          ),
    ];
  }
}

class AddonPlayback {
  const AddonPlayback(
    this.protocol,
    this.addons,
    this.cancellation, {
    this.torrentCompanion,
    this.initializeTorrent,
    this.policy = ContentSafetyPolicy.current,
  });

  final AddonProtocol protocol;
  final List<NetworkAddon> addons;
  final AddonCancellation cancellation;
  final TorrentCompanion? torrentCompanion;
  final Future<TorrentCompanion?> Function()? initializeTorrent;
  final ContentSafetyPolicy policy;
  AddonContentPolicy get _content => AddonContentPolicy.fromPolicy(policy);

  AddonLibrary _library(NetworkAddon addon) =>
      AddonLibrary(protocol, addon, cancellation, policy: _content);

  Future<
    ({
      MediaPlaybackItem? item,
      List<Uri> external,
      int unsupported,
      int failedSources,
      int compatibleSources,
    })
  >
  resolve(
    NetworkAddon? owner,
    AddonMedia media,
    AddonEpisode episode, {
    List<String>? videoIds,
    List<String>? streamTypes,
    MediaItem? libraryItem,
    String? preferredAddonKey,
    List<AddonEpisode>? libraryEpisodes,
    bool refresh = false,
  }) async {
    if (!isAddonVideoType(media.type) ||
        (libraryItem != null && isReadingMedia(libraryItem))) {
      throw const AddonException('This title does not support video playback.');
    }
    final AddonRating episodeRating = AddonContentPolicy.rating(
      media.extended ? episode.data['classification'] : null,
    );
    final classifiedSelection =
        libraryItem != null &&
        owner == null &&
        preferredAddonKey != null &&
        !policy.allowsSources(libraryItem) &&
        policy.allowsClassifiedUserVideo(libraryItem);
    final bool trustedTitle =
        libraryItem != null &&
        (classifiedSelection || policy.allowsSources(libraryItem));
    if (libraryItem != null && !trustedTitle) {
      throw const AddonException(
        'This episode is restricted by your edition’s content policy.',
      );
    }
    if ((!trustedTitle && !_content.allows([media.rating])) ||
        !_content.allowsTransport([
          if (owner != null) owner.rating,
          media.rating,
          episodeRating,
        ])) {
      throw const AddonException(
        'This episode is restricted by your edition’s content policy.',
      );
    }
    final List<String> ids = videoIds ?? [episode.id];
    final types = (streamTypes ?? [media.type])
        .where(isAddonVideoType)
        .toList();
    final List<AddonJson> embedded = addonObjects(episode.data['streams']);
    final eligible = addons
        .where(
          (addon) =>
              (preferredAddonKey == null || addon.key == preferredAddonKey) &&
              _library(addon).allows(const []) &&
              types.any(
                (type) =>
                    addon.canStream(type) &&
                    ids.any(
                      (id) => addon.manifest.supports('stream', type, id),
                    ),
              ),
        )
        .take(8)
        .toList(growable: false);
    final sources = owner != null && owner.enabled && embedded.isNotEmpty
        ? [
            (
              addon: owner,
              videoId: episode.id,
              type: media.type,
              streams: embedded,
              failed: false,
            ),
          ]
        : await Future.wait([
            for (final addon in eligible)
              _findStreams(addon, types, ids, refresh: refresh),
          ]);
    final List<MediaServer> servers = [];
    final sourceRatings = <ContentRating>{
      if (media.rating != ContentRating.unknown) media.rating,
      if (episodeRating != ContentRating.unknown) episodeRating,
      if (owner != null && owner.rating != ContentRating.unknown) owner.rating,
    };
    final List<Uri> external = [];
    final subtitleResponses = <String, List<AddonJson>>{};
    var unsupported = 0;
    Future<TorrentCompanion?>? initialization;
    AddonException? torrentFailure;
    for (final source in sources) {
      final NetworkAddon addon = source.addon;
      if (source.streams.isEmpty) continue;
      final String videoId = source.videoId;
      final String type = source.type;
      final List<AddonJson> extra = await _streamDetails(
        addon,
        type,
        videoId,
        refresh: refresh,
      );
      for (final AddonJson streamData in source.streams.take(50)) {
        final AddonStream stream = AddonStream(streamData);
        final streamRating = AddonContentPolicy.rating(
          streamData['classification'],
        );
        if (!_content.allowsTransport([addon.rating, streamRating])) {
          unsupported++;
          continue;
        }
        if (stream.kind == AddonStreamKind.external ||
            stream.kind == AddonStreamKind.youtube) {
          try {
            final Uri url = stream.kind == AddonStreamKind.youtube
                ? Uri.https('www.youtube.com', '/watch', {
                    'v': stream.youtubeId!,
                  })
                : addon.mediaUrl(stream.external!);
            external.add(url);
          } on AddonException {
            unsupported++;
          }
          continue;
        }
        final TorrentSource? torrent = stream.torrent;
        TorrentCompanion? companion;
        if (torrentBuildIncluded &&
            !kIsWeb &&
            torrent != null &&
            stream.kind == AddonStreamKind.torrent) {
          try {
            companion =
                torrentCompanion ??
                await (initialization ??=
                    initializeTorrent?.call() ??
                    Future<TorrentCompanion?>.value());
          } on AddonException catch (error) {
            torrentFailure = error;
          }
          cancellation.check();
        }
        final bool viaTorrent =
            stream.kind == AddonStreamKind.torrent &&
            torrent != null &&
            companion != null;
        if (!addonMediaPlaybackAvailable ||
            (stream.kind != AddonStreamKind.http && !viaTorrent)) {
          unsupported++;
          continue;
        }
        try {
          final Uri url = viaTorrent
              ? companion.mediaUrl(torrent)
              : addon.mediaUrl(stream.direct!);
          final access = AddonMediaAccess(
            url: url,
            addonOrigin: viaTorrent ? url.origin : addon.url.origin,
            allowLocal: viaTorrent || addon.allowLocal,
            isTorrent: viaTorrent,
            managedTorrent: viaTorrent && companion.managed,
            restrictToSourceOrigin: viaTorrent,
            headers: viaTorrent ? const {} : stream.requestHeaders,
          );
          if (url.path.toLowerCase().endsWith('.mpd') ||
              !access.canPlay ||
              (kIsWeb && stream.hints['notWebReady'] == true)) {
            unsupported++;
            continue;
          }
          final List<AddonJson> matches = extra
              .where(
                (row) => stream.direct != null && row['url'] == stream.direct,
              )
              .toList();
          final AddonJson details = matches.length == 1
              ? matches.single
              : const {};
          if (!_content.allowsTransport([
            addon.rating,
            media.rating,
            AddonContentPolicy.rating(
              media.extended ? episode.data['classification'] : null,
            ),
            AddonContentPolicy.rating(details['classification']),
          ])) {
            unsupported++;
            continue;
          }
          sourceRatings.addAll([
            if (addon.rating != ContentRating.unknown) addon.rating,
            if (streamRating != ContentRating.unknown) streamRating,
            if (AddonContentPolicy.rating(details['classification'])
                case final rating when rating != ContentRating.unknown)
              rating,
          ]);
          final String release = addonText(details['releaseId']) ?? '';
          final int? lengthMs = details['durationMs'] is int
              ? details['durationMs']! as int
              : null;
          final List<VideoSegment> segments = addonObjects(
            details['segments'],
          ).map(VideoSegment.fromJson).whereType<VideoSegment>().toList();
          final String baseKey = _key([
            addon.key,
            media.id,
            videoId,
            release,
            viaTorrent
                ? '${torrent.infoHash}:${torrent.fileIndex ?? 'largest'}'
                : stream.direct!,
          ]);
          // Keep distinct headers / tracks selectable even on a shared locator.
          var key = baseKey;
          for (var i = 2; servers.any((server) => server.id == key); i++) {
            key = _key([baseKey, '$i']);
          }
          final Set<String> subtitleUrls = {};
          final List<SubtitleTrack> subtitles = [];
          for (final AddonJson subtitle in stream.subtitles) {
            _addSubtitle(addon, subtitle, subtitleUrls, subtitles);
          }
          final Map<String, String> extras = {
            for (final String hint in ['videoHash', 'videoSize', 'filename'])
              if (addonText(stream.hints[hint]) case final String value)
                hint: value
              else if (hint == 'videoSize' && stream.hints[hint] is int)
                hint: '${stream.hints[hint]}',
          };
          for (final NetworkAddon provider
              in addons
                  .where(
                    (candidate) =>
                        !classifiedSelection &&
                        candidate.enabled &&
                        _library(candidate).allows(const []) &&
                        candidate.manifest.supports('subtitles', type, videoId),
                  )
                  .take(4)) {
            final requestKey = jsonEncode([
              provider.key,
              type,
              videoId,
              extras,
            ]);
            final entries = subtitleResponses[requestKey] ??= await _list(
              provider,
              'subtitles',
              type,
              videoId,
              'subtitles',
              extras: extras,
              refresh: refresh,
            );
            for (final AddonJson subtitle in entries) {
              _addSubtitle(provider, subtitle, subtitleUrls, subtitles);
            }
          }
          final provider = streamText(addon.manifest.name) ?? 'Addon';
          final lines = stream.displayLines(provider, streamData, details);
          final cc = <String>{
            for (final track in subtitles) ?streamText(track.language),
          };
          final name = lines.take(2).join(' · ');
          servers.add(
            MediaServer(
              id: key,
              name: [
                if (viaTorrent) 'BitTorrent',
                if (name.isNotEmpty)
                  name.length > 160 ? '${name.substring(0, 159)}…' : name,
                if (name.isEmpty && !viaTorrent) 'Stream',
                if (subtitles.isNotEmpty) 'CC ×${subtitles.length}',
              ].join(' · '),
              variantLines: [
                ...lines,
                if (subtitles.isNotEmpty)
                  'CC ×${subtitles.length}  ${cc.join(' / ')}',
              ],
              reportedSeeds: stream.reportedSeeds,
              sourceName: provider,
              url: url.origin,
              headers: access.headers,
              subtitles: subtitles,
              addonMedia: access,
              portableSourceHint: addon.sourceHint,
              addonDownload:
                  policy.distribution.allowsAddonDownloadClaim(
                        sourceAllows: details['downloadAllowed'] == true,
                        sourceDenies:
                            stream.hints['downloadAllowed'] == false ||
                            details['downloadAllowed'] == false,
                      ) &&
                      embedded.isEmpty &&
                      !viaTorrent &&
                      downloadableAddonId(media.id) &&
                      downloadableAddonId(videoId) &&
                      addonVideoTypes.contains(type)
                  ? (
                      addonKey: addon.key,
                      mediaType: type,
                      mediaId: media.id,
                      videoId: videoId,
                      sourceId: key,
                      videoFingerprint: viaTorrent
                          ? null
                          : _downloadFingerprint(url, stream.hints, release),
                    )
                  : null,
              streamType: switch (url.path.toLowerCase()) {
                final String path when path.endsWith('.m3u8') => StreamType.hls,
                final String path when path.endsWith('.mpd') => StreamType.dash,
                final String path when path.endsWith('.mp4') => StreamType.mp4,
                _ => StreamType.unknown,
              },
              timing: StreamTiming(
                videoId: videoId,
                mediaType: type,
                releaseId: release,
                duration:
                    lengthMs != null &&
                        lengthMs > 0 &&
                        lengthMs <= const Duration(hours: 48).inMilliseconds
                    ? Duration(milliseconds: lengthMs)
                    : null,
                segments: segments,
              ),
            ),
          );
        } on AddonException {
          unsupported++;
        }
      }
    }
    cancellation.check();
    if (servers.isEmpty && external.isEmpty && torrentFailure != null) {
      throw torrentFailure;
    }
    final episodes =
        libraryEpisodes ??
        (const {'series', 'anime'}.contains(media.type)
            ? AddonEpisode.fromMedia(media)
            : const <AddonEpisode>[]);
    final Map<int, List<Episode>> bySeason = {};
    for (final AddonEpisode listed in episodes) {
      (bySeason[listed.season] ??= []).add(
        Episode(
          id: listed.selectionId,
          number: listed.number,
          title: listed.title,
        ),
      );
    }
    final display = libraryItem == null ? null : policy.forDisplay(libraryItem);
    return (
      item: servers.isEmpty
          ? null
          : MediaPlaybackItem(
              id:
                  libraryItem?.id ??
                  'addon:${_key([owner!.key, media.type, media.id])}',
              contentMedia: libraryItem,
              classifiedUserVideo: classifiedSelection,
              sourceRatings: Set.unmodifiable(sourceRatings),
              title: display?.title ?? media.title,
              mediaType:
                  libraryItem?.type ??
                  (switch (media.type) {
                    'movie' => MediaType.movie,
                    'anime' => MediaType.anime,
                    _ => MediaType.series,
                  }),
              subtitle: episode.title,
              originalTitle: display?.originalTitle ?? '',
              posterUrl: display?.posterUrl ?? '',
              backdropUrl: display?.backdropUrl ?? '',
              externalIds: libraryItem?.externalIds ?? const {},
              episodeCount: libraryItem?.episodeCount,
              mediaStatusLabel: libraryItem?.statusLabel ?? '',
              servers: servers,
              seasons: [
                for (final MapEntry<int, List<Episode>> season
                    in bySeason.entries)
                  Season(
                    number: season.key,
                    title: 'Season ${season.key}',
                    episodes: season.value,
                  ),
              ],
              currentEpisodeId: episode.selectionId,
              episodeNumber: episode.number.toDouble(),
              seasonNumber: episode.season,
            ),
      external: external,
      unsupported: unsupported,
      failedSources: sources.where((source) => source.failed).length,
      compatibleSources: eligible.length,
    );
  }

  Future<MediaServer?> resolveDownload(AddonDownloadTarget target) async {
    if (!policy.distribution.allowsAddonDownloads) return null;
    final addon = addons
        .where((entry) => entry.enabled && entry.key == target.addonKey)
        .firstOrNull;
    if (addon == null) return null;
    final preview = AddonMedia({
      'id': target.mediaId,
      'type': target.mediaType,
      'name': target.mediaId,
    }, expectedType: target.mediaType);
    final media = await _library(
      addon,
    ).metadata(preview, extended: false, refresh: true);
    final result =
        await AddonPlayback(
          protocol,
          [addon],
          cancellation,
          torrentCompanion: torrentCompanion,
          policy: policy,
        ).resolve(
          addon,
          media,
          AddonEpisode(target.videoId, '', 1, 1, const {}),
          refresh: true,
        );
    final servers = result.item?.servers ?? const <MediaServer>[];
    final exact = servers.where(
      (server) =>
          server.addonDownload?.sourceId == target.sourceId &&
          (target.videoFingerprint == null ||
              server.addonDownload?.videoFingerprint ==
                  target.videoFingerprint),
    );
    if (exact.isNotEmpty) return exact.length == 1 ? exact.single : null;
    final fingerprint = target.videoFingerprint;
    if (fingerprint == null) return null;
    final matching = servers.where(
      (server) => server.addonDownload?.videoFingerprint == fingerprint,
    );
    return matching.length == 1 ? matching.single : null;
  }

  static String? _downloadFingerprint(
    Uri url,
    AddonJson hints,
    String release,
  ) {
    final hash = addonText(hints['videoHash'])?.toLowerCase();
    final size = int.tryParse(hints['videoSize']?.toString() ?? '');
    if (hash == null ||
        !RegExp(r'^[a-f0-9]{16}$').hasMatch(hash) ||
        size == null ||
        size <= 0) {
      return null;
    }
    return _key([url.origin, hash, '$size', release]);
  }

  Future<
    ({
      NetworkAddon addon,
      String videoId,
      String type,
      List<AddonJson> streams,
      bool failed,
    })
  >
  _findStreams(
    NetworkAddon addon,
    List<String> types,
    List<String> videoIds, {
    required bool refresh,
  }) async {
    var failed = false;
    for (final type in types.where(addon.canStream)) {
      for (final id in videoIds) {
        cancellation.check();
        if (!addon.manifest.supports('stream', type, id)) continue;
        try {
          final data = await _library(
            addon,
          ).resource('stream', type, id, refresh: refresh);
          final streams = addonObjects(data['streams']);
          if (streams.isNotEmpty) {
            return (
              addon: addon,
              videoId: id,
              type: type,
              streams: streams,
              failed: false,
            );
          }
        } on AddonException {
          cancellation.check();
          failed = true;
        }
      }
    }
    return (
      addon: addon,
      videoId: '',
      type: '',
      streams: const <AddonJson>[],
      failed: failed,
    );
  }

  void _addSubtitle(
    NetworkAddon addon,
    AddonJson entry,
    Set<String> seen,
    List<SubtitleTrack> tracks,
  ) {
    final String? value = addonText(entry['url'], max: 8192);
    final String? id = addonText(entry['id']);
    final String? lang = addonText(entry['lang']);
    if (value == null || id == null || lang == null) return;
    try {
      final Uri url = addon.mediaUrl(value);
      if (!seen.add(url.toString())) return;
      tracks.add(
        SubtitleTrack(
          id: _key([addon.key, id]),
          label: addonText(entry['label']) ?? lang,
          url: url.toString(),
          language: lang,
          readText: () => protocol.transport.text(
            url,
            allowLocal: addon.permitsLocal(url),
            cancellation: AddonCancellation(),
          ),
        ),
      );
    } on AddonException {
      // Skip malformed or unauthorized track URLs.
    }
  }

  Future<List<AddonJson>> _streamDetails(
    NetworkAddon addon,
    String type,
    String id, {
    required bool refresh,
  }) async {
    if (addon.capabilities?.versions['streamDetails'] != 1) return const [];
    return _list(
      addon,
      'stream-details',
      type,
      id,
      'streams',
      extended: true,
      refresh: refresh,
    );
  }

  Future<List<AddonJson>> _list(
    NetworkAddon addon,
    String resource,
    String type,
    String id,
    String field, {
    bool extended = false,
    Map<String, String> extras = const {},
    bool refresh = false,
  }) async {
    try {
      final AddonJson data = await _library(addon).resource(
        resource,
        type,
        id,
        extended: extended,
        extras: extras,
        refresh: refresh,
      );
      return addonObjects(data[field]);
    } on AddonException {
      return const [];
    }
  }

  static String _key(List<String> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();
}
