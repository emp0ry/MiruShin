import '../../../core/constants/app_constants.dart';
import '../../../shared/models/media_item.dart';
import 'discord_rpc_models.dart';

/// The desktop connection and mobile SDK send the same activity for a video
/// or a manga chapter.
class DiscordActivity {
  const DiscordActivity._({
    required this.name,
    required this.type,
    this.details,
    this.detailsUrl,
    this.state,
    this.stateUrl,
    this.timestamps,
    this.assets,
    this.buttons = const <DiscordActivityButton>[],
  });

  final String name;
  final int type;
  final String? details;
  final String? detailsUrl;
  final String? state;
  final String? stateUrl;
  final DiscordActivityTimestamps? timestamps;
  final DiscordActivityAssets? assets;
  final List<DiscordActivityButton> buttons;

  static DiscordActivity of(DiscordRpcPresence presence) {
    final String details = _truncate(presence.title, 128);
    final String state = _truncate(_stateLabel(presence), 128);
    final String mediaUrl = _normalizedMediaUrl(presence.mediaUrl);
    final String posterUrl = _normalizedMediaUrl(presence.posterUrl);
    final String largeImage = posterUrl.isNotEmpty
        ? posterUrl
        : AppConstants.discordRpcLogoImageUrl;

    final reading = presence.reading;
    final DiscordActivityTimestamps? timestamps = reading != null
        ? DiscordActivityTimestamps(start: reading.startedAt)
        : presence.isPlaying
        ? _buildTimestamps(presence.position, presence.duration)
        : null;

    return DiscordActivity._(
      name: AppConstants.appName,
      type: 3,
      details: details,
      detailsUrl: mediaUrl.isEmpty ? null : mediaUrl,
      state: state,
      stateUrl: mediaUrl.isEmpty ? null : mediaUrl,
      timestamps: timestamps,
      assets: DiscordActivityAssets(
        largeImage: largeImage,
        largeText: details,
        largeUrl: mediaUrl.isEmpty ? AppConstants.appWebsiteUrl : mediaUrl,
        smallImage: AppConstants.discordRpcLogoImageUrl,
        smallText: AppConstants.appName,
        smallUrl: AppConstants.appWebsiteUrl,
      ),
      buttons: <DiscordActivityButton>[
        if (mediaUrl.isNotEmpty)
          DiscordActivityButton(label: 'Open in MiruShin', url: mediaUrl)
        else
          const DiscordActivityButton(
            label: 'Visit Website',
            url: AppConstants.appWebsiteUrl,
          ),
        const DiscordActivityButton(
          label: 'Download MiruShin',
          url: AppConstants.appDownloadsUrl,
        ),
      ],
    );
  }

  static DiscordActivityTimestamps? _buildTimestamps(
    Duration position,
    Duration duration,
  ) {
    final Duration safePosition = position < Duration.zero
        ? Duration.zero
        : position;
    final DateTime start = DateTime.now().subtract(safePosition);
    final DateTime? end = duration > Duration.zero ? start.add(duration) : null;
    return DiscordActivityTimestamps(start: start, end: end);
  }

  static String _stateLabel(DiscordRpcPresence presence) {
    if (presence.mediaType == MediaType.manga) {
      final progress = presence.reading;
      if (progress == null) return 'Reading manga';
      final chapter = progress.chapter;
      final total = progress.chapters;
      var label = 'Reading manga';
      if (chapter != null && chapter.isFinite && chapter >= 0) {
        label = 'Chapter ${_displayNumber(chapter)}';
        if (total != null && total > 0 && total >= chapter) {
          label += ' of $total';
        }
      }
      return '$label · Page ${progress.page} of ${progress.pages}';
    }
    if (presence.mediaType == MediaType.movie) {
      return 'Movie';
    }

    final String episode = _episodeLabel(
      presence.episodeNumber,
      presence.episodeCount,
    );
    if (episode.isEmpty) {
      return presence.mediaType == MediaType.anime ? 'Anime' : 'TV Show';
    }

    return episode;
  }

  static String _episodeLabel(double episodeNumber, int? episodeCount) {
    if (episodeNumber <= 0) {
      return '';
    }
    final String number = _displayNumber(episodeNumber);
    final String total = episodeCount != null && episodeCount > 0
        ? episodeCount.toString()
        : '?';
    return 'Episode $number of $total';
  }

  static String _displayNumber(num number) {
    if (number == number.roundToDouble()) return number.round().toString();
    return number.toString();
  }

  static String _normalizedMediaUrl(String? raw) {
    final String trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return '';
    }
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return '';
    }
    final String scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return '';
    }
    return uri.toString();
  }

  static String _truncate(String value, int maxLength) {
    final String trimmed = value.trim();
    if (trimmed.length <= maxLength) {
      return trimmed;
    }
    if (maxLength <= 3) {
      return trimmed.substring(0, maxLength);
    }
    return '${trimmed.substring(0, maxLength - 3)}...';
  }

  Map<String, Object?> toJson() {
    final Map<String, Object?> json = <String, Object?>{
      'name': name,
      'type': type,
      'details': details,
      'details_url': detailsUrl,
      'state': state,
      'state_url': stateUrl,
      'timestamps': timestamps?.toJson(),
      'assets': assets?.toJson(),
      'buttons': buttons.isEmpty
          ? null
          : buttons.map((button) => button.toJson()).toList(growable: false),
    };
    json.removeWhere((_, Object? value) => value == null);
    return json;
  }
}

class DiscordActivityAssets {
  const DiscordActivityAssets({
    this.largeImage,
    this.largeText,
    this.largeUrl,
    this.smallImage,
    this.smallText,
    this.smallUrl,
  });

  final String? largeImage;
  final String? largeText;
  final String? largeUrl;
  final String? smallImage;
  final String? smallText;
  final String? smallUrl;

  Map<String, Object?> toJson() {
    final Map<String, Object?> json = <String, Object?>{
      'large_image': largeImage,
      'large_text': largeText,
      'large_url': largeUrl,
      'small_image': smallImage,
      'small_text': smallText,
      'small_url': smallUrl,
    };
    json.removeWhere((_, Object? value) => value == null);
    return json;
  }
}

class DiscordActivityButton {
  const DiscordActivityButton({required this.label, required this.url});

  final String label;
  final String url;

  Map<String, String> toJson() => <String, String>{'label': label, 'url': url};
}

class DiscordActivityTimestamps {
  const DiscordActivityTimestamps({this.start, this.end});

  final DateTime? start;
  final DateTime? end;

  Map<String, Object?> toJson() {
    final Map<String, Object?> json = <String, Object?>{
      'start': start == null ? null : start!.millisecondsSinceEpoch ~/ 1000,
      'end': end == null ? null : end!.millisecondsSinceEpoch ~/ 1000,
    };
    json.removeWhere((_, Object? value) => value == null);
    return json;
  }
}
