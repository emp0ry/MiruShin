import '../../../shared/models/media_item.dart';

class DiscordRpcPresence {
  const DiscordRpcPresence({
    required this.title,
    required this.mediaType,
    required this.position,
    required this.duration,
    this.subtitle = '',
    this.posterUrl = '',
    this.mediaUrl,
    this.seasonNumber = 1,
    this.episodeNumber = 0,
    this.episodeCount,
    this.isPlaying = true,
    this.reading,
  });

  final String title;
  final MediaType mediaType;
  final Duration position;
  final Duration duration;
  final String subtitle;
  final String posterUrl;
  final String? mediaUrl;
  final int seasonNumber;
  final double episodeNumber;
  final int? episodeCount;
  final bool isPlaying;
  final DiscordReadingProgress? reading;
}

typedef DiscordReadingProgress = ({
  num? chapter,
  int? chapters,
  int page,
  int pages,
  DateTime startedAt,
});
