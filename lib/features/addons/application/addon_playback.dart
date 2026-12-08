import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../shared/models/media_item.dart';
import '../../player/domain/player_models.dart';
import '../../player/domain/video_segments.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_media.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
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
  const AddonPlayback(this.protocol, this.addons, this.cancellation);

  final AddonProtocol protocol;
  final List<NetworkAddon> addons;
  final AddonCancellation cancellation;

  AddonLibrary _library(NetworkAddon addon) =>
      AddonLibrary(protocol, addon, cancellation);

  Future<({MediaPlaybackItem? item, List<Uri> external, int unsupported})>
  resolve(NetworkAddon owner, AddonMedia media, AddonEpisode episode) async {
    final AddonLibrary library = _library(owner);
    if (!library.allows([
      media.rating,
      AddonContentPolicy.rating(
        media.extended ? episode.data['classification'] : null,
      ),
    ])) {
      throw const AddonException(
        'This episode is restricted by your edition’s content policy.',
      );
    }
    final List<AddonJson> embedded = addonObjects(episode.data['streams']);
    final List<NetworkAddon> eligible = addons
        .where(
          (NetworkAddon addon) =>
              addon.enabled &&
              _library(addon).allows(const []) &&
              addon.manifest.supports('stream', media.type, episode.id),
        )
        .take(8)
        .toList();
    final List<({NetworkAddon addon, List<AddonJson> streams})> sources =
        embedded.isNotEmpty
        ? [(addon: owner, streams: embedded)]
        : await Future.wait([
            for (final NetworkAddon addon in eligible)
              _list(
                addon,
                'stream',
                media.type,
                episode.id,
                'streams',
              ).then((streams) => (addon: addon, streams: streams)),
          ]);
    final List<MediaServer> servers = [];
    final List<Uri> external = [];
    var unsupported = 0;
    for (final source in sources) {
      final NetworkAddon addon = source.addon;
      if (source.streams.isEmpty) continue;
      final List<AddonJson> extra = await _streamDetails(
        addon,
        media.type,
        episode.id,
      );
      for (final AddonJson streamData in source.streams.take(50)) {
        final AddonStream stream = AddonStream(streamData);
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
        if (stream.kind != AddonStreamKind.http) {
          unsupported++;
          continue;
        }
        try {
          final Uri url = addon.mediaUrl(stream.direct!);
          final List<AddonJson> matches = extra
              .where((row) => row['url'] == stream.direct)
              .toList();
          final AddonJson details = matches.length == 1
              ? matches.single
              : const {};
          if (!AddonContentPolicy.current.allows([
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
          final String release = addonText(details['releaseId']) ?? '';
          final int? lengthMs = details['durationMs'] is int
              ? details['durationMs']! as int
              : null;
          final List<VideoSegment> segments = addonObjects(
            details['segments'],
          ).map(VideoSegment.fromJson).whereType<VideoSegment>().toList();
          final String key = _key([
            addon.key,
            media.id,
            episode.id,
            release,
            stream.direct!,
          ]);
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
                        candidate.enabled &&
                        _library(candidate).allows(const []) &&
                        candidate.manifest.supports(
                          'subtitles',
                          media.type,
                          episode.id,
                        ),
                  )
                  .take(4)) {
            for (final AddonJson subtitle in await _list(
              provider,
              'subtitles',
              media.type,
              episode.id,
              'subtitles',
              extras: extras,
            )) {
              _addSubtitle(provider, subtitle, subtitleUrls, subtitles);
            }
          }
          final String? resolution = addonText(details['resolution']);
          final String? hdr = addonText(details['hdr']);
          servers.add(
            MediaServer(
              id: key,
              name: [stream.label, ?resolution, ?hdr].join(' · '),
              sourceName: addon.manifest.name,
              url: url.toString(),
              headers: stream.requestHeaders,
              subtitles: subtitles,
              validateNetworkSource: () => validateAddonMediaDestination(
                url,
                allowLocal: addon.permitsLocal(url),
              ),
              streamType: switch (url.path.toLowerCase()) {
                final String path when path.endsWith('.m3u8') => StreamType.hls,
                final String path when path.endsWith('.mpd') => StreamType.dash,
                final String path when path.endsWith('.mp4') => StreamType.mp4,
                _ => StreamType.unknown,
              },
              timing: StreamTiming(
                videoId: episode.id,
                mediaType: media.type,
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
    final List<AddonEpisode> episodes = media.type == 'series'
        ? AddonEpisode.fromMedia(media)
        : const [];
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
    return (
      item: servers.isEmpty
          ? null
          : MediaPlaybackItem(
              id: 'addon:${_key([owner.key, media.type, media.id])}',
              title: media.title,
              mediaType: media.type == 'movie'
                  ? MediaType.movie
                  : MediaType.series,
              subtitle: episode.title,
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
    String id,
  ) async {
    if (addon.capabilities?.versions['streamDetails'] != 1) return const [];
    return _list(addon, 'stream-details', type, id, 'streams', extended: true);
  }

  Future<List<AddonJson>> _list(
    NetworkAddon addon,
    String resource,
    String type,
    String id,
    String field, {
    bool extended = false,
    Map<String, String> extras = const {},
  }) async {
    try {
      final AddonJson data = await _library(
        addon,
      ).resource(resource, type, id, extended: extended, extras: extras);
      return addonObjects(data[field]);
    } on AddonException {
      return const [];
    }
  }

  static String _key(List<String> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();
}
