import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show NavigatorState;

import '../../../core/content/content_safety_policy.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/data/addon_media_session.dart';
import '../../addons/protocol/addon_download_target.dart';
import '../../metadata/domain/anime_episode_metadata.dart';
import '../../watch/domain/normalized_models.dart';
import 'video_segments.dart';

enum StreamType { mp4, hls, dash, unknown }

/// Native playback engine used by PlayerEngineFactory.
///
/// Auto uses FVP on Linux and for process-unsafe Windows DASH playback. Other
/// native source/platform combinations use MediaKit first, retry direct when
/// the local proxy fails, then fall back to FVP through the same proxy/direct
/// sequence.
enum PlayerBackend { auto, mpv, fvp }

/// A session-only hint for opening the next episode. It is not a global
/// player setting: each source must still pass the normal capability checks.
class PlaybackRouteHint {
  const PlaybackRouteHint({required this.backend, required this.direct});

  final PlayerBackend backend;
  final bool direct;
}

enum SeekPreviewMode { progressive, onDemand }

extension SeekPreviewModeLabel on SeekPreviewMode {
  String get title => switch (this) {
    SeekPreviewMode.progressive => 'Progressive timeline',
    SeekPreviewMode.onDemand => 'On demand',
  };

  String get description => switch (this) {
    SeekPreviewMode.progressive =>
      'Builds previews across the timeline in the background.',
    SeekPreviewMode.onDemand =>
      'Builds a preview only when you move across the timeline.',
  };
}

List<PlayerBackend> availablePlayerBackends({
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  final TargetPlatform targetPlatform = platform ?? defaultTargetPlatform;
  if (!isWeb && targetPlatform == TargetPlatform.linux) {
    return const <PlayerBackend>[PlayerBackend.auto, PlayerBackend.fvp];
  }
  return PlayerBackend.values;
}

PlayerBackend visiblePlayerBackend(
  PlayerBackend backend, {
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  final List<PlayerBackend> backends = availablePlayerBackends(
    platform: platform,
    isWeb: isWeb,
  );
  return backends.contains(backend) ? backend : PlayerBackend.auto;
}

extension PlayerBackendLabel on PlayerBackend {
  String get title {
    switch (this) {
      case PlayerBackend.auto:
        return 'Auto';
      case PlayerBackend.mpv:
        return 'MPV / MediaKit';
      case PlayerBackend.fvp:
        return 'FVP / MDK';
    }
  }

  String get description {
    switch (this) {
      case PlayerBackend.auto:
        return 'Recommended. Uses FVP on Linux and Windows DASH; elsewhere tries MPV with proxy, MPV direct, FVP with proxy, then FVP direct.';
      case PlayerBackend.mpv:
        return 'MPV-like backend. Best for HLS, buffering, subtitles and speed.';
      case PlayerBackend.fvp:
        return 'Legacy FVP / MDK backend with improved buffering fallback.';
    }
  }
}

StreamType streamTypeFrom(String s) {
  switch (s.toUpperCase()) {
    case 'HLS':
      return StreamType.hls;
    case 'MP4':
      return StreamType.mp4;
    case 'DASH':
      return StreamType.dash;
    default:
      return StreamType.unknown;
  }
}

class StreamQuality {
  const StreamQuality({
    required this.id,
    required this.label,
    required this.url,
    this.headers = const <String, String>{},
    this.height,
    this.bitrate,
    this.isAuto = false,
  });

  final String id;
  final String label;
  final String url;
  final Map<String, String> headers;
  final int? height;
  final int? bitrate;
  final bool isAuto;

  static const StreamQuality auto = StreamQuality(
    id: 'auto',
    label: 'Auto',
    url: '',
    isAuto: true,
  );
}

class VoiceOverTrack {
  const VoiceOverTrack({
    required this.id,
    required this.label,
    this.url,
    this.headers = const <String, String>{},
    this.qualities = const <StreamQuality>[],
    this.subtitles = const <SubtitleTrack>[],
    this.streamType = StreamType.unknown,
  });

  final String id;
  final String label;
  final String? url;
  final Map<String, String> headers;
  final List<StreamQuality> qualities;
  final List<SubtitleTrack> subtitles;
  final StreamType streamType;
}

enum SubtitleFormat { srt, vtt, ass, unknown }

class SubtitleTrack {
  const SubtitleTrack({
    required this.id,
    required this.label,
    required this.url,
    this.language = '',
    this.readText,
    this.format = SubtitleFormat.unknown,
    this.headers = const <String, String>{},
  });

  final String id;
  final String label;
  final String url;
  final String language;
  final Future<String> Function()? readText;
  final SubtitleFormat format;
  final Map<String, String> headers;
}

class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  bool contains(Duration position, Duration offset) {
    final Duration adjusted = position + offset;
    return adjusted >= start && adjusted <= end;
  }
}

enum SkipMarkersSource { addon, mirushin }

class SkipMarkers {
  const SkipMarkers({
    this.openingStart,
    this.openingEnd,
    this.endingStart,
    this.endingEnd,
    this.otherSegments = const [],
  });

  final Duration? openingStart;
  final Duration? openingEnd;
  final Duration? endingStart;
  final Duration? endingEnd;
  final List<VideoSegment> otherSegments;

  factory SkipMarkers.fromSegments(List<VideoSegment> segments) {
    VideoSegment? opening;
    VideoSegment? ending;
    final List<VideoSegment> other = [];
    for (final VideoSegment segment in segments) {
      if (segment.type == 'opening') {
        opening = segment;
      } else if (segment.type == 'ending') {
        ending = segment;
      } else {
        other.add(segment);
      }
    }
    return SkipMarkers(
      openingStart: opening?.start,
      openingEnd: opening?.end,
      endingStart: ending?.start,
      endingEnd: ending?.end,
      otherSegments: other,
    );
  }

  List<VideoSegment> get segments => [
    if (hasOpening) VideoSegment('opening', openingStart!, openingEnd!),
    if (hasEnding) VideoSegment('ending', endingStart!, endingEnd!),
    ...otherSegments,
  ];

  bool get hasOpening => openingStart != null && openingEnd != null;
  bool get hasEnding => endingStart != null && endingEnd != null;
  bool get isEmpty => !hasOpening && !hasEnding && otherSegments.isEmpty;

  SkipMarkers withFallback(SkipMarkers fallback) {
    return SkipMarkers(
      openingStart: hasOpening ? openingStart : fallback.openingStart,
      openingEnd: hasOpening ? openingEnd : fallback.openingEnd,
      endingStart: hasEnding ? endingStart : fallback.endingStart,
      endingEnd: hasEnding ? endingEnd : fallback.endingEnd,
      otherSegments: otherSegments.isEmpty
          ? fallback.otherSegments
          : otherSegments,
    );
  }
}

class Episode {
  const Episode({
    required this.id,
    required this.number,
    required this.title,
    this.thumbnailUrl = '',
    this.duration,
    this.progress = Duration.zero,
  });

  final String id;
  final int number;
  final String title;
  final String thumbnailUrl;
  final Duration? duration;
  final Duration progress;
}

class Season {
  const Season({
    required this.number,
    required this.title,
    required this.episodes,
  });

  final int number;
  final String title;
  final List<Episode> episodes;
}

class MediaServer {
  const MediaServer({
    required this.id,
    required this.name,
    required this.sourceName,
    required this.url,
    this.headers = const <String, String>{},
    this.streamType = StreamType.unknown,
    this.timing,
    this.addonMedia,
    this.variantLines = const [],
    this.reportedSeeds,
    this.addonDownload,
    this.portableSourceHint,
    this.qualities = const <StreamQuality>[],
    this.voiceoverId,
    this.voiceovers = const <VoiceOverTrack>[],
    this.subtitles = const <SubtitleTrack>[],
  });

  final String id;
  final String name;
  final String sourceName;
  final String url;
  final Map<String, String> headers;
  final StreamType streamType;
  final StreamTiming? timing;
  final AddonMediaAccess? addonMedia;
  // Transient provider metadata, separate from the playback locator.
  final List<String> variantLines;
  final int? reportedSeeds;
  final AddonDownloadTarget? addonDownload;
  // Opaque hint for ranking an eligible, installed addon. Not a stream locator.
  final String? portableSourceHint;
  final List<StreamQuality> qualities;
  final String? voiceoverId;
  final List<VoiceOverTrack> voiceovers;
  final List<SubtitleTrack> subtitles;
}

enum PlaybackStartPolicy {
  /// Resume the newest saved position, preserving an explicit later start.
  resumeSaved,

  /// Start this playback at 00:00 without deleting previously saved progress.
  forceBeginning,

  /// Use [MediaPlaybackItem.startPosition] exactly.
  explicitPosition,
}

const List<double> playerPlaybackSpeedOptions = <double>[
  0.25,
  0.5,
  0.75,
  1,
  1.25,
  1.5,
  1.75,
  2,
  2.25,
  2.5,
  2.75,
  3,
];

class PlayerNextEpisodeResult {
  const PlayerNextEpisodeResult({
    this.startInFullscreen = false,
    this.startPolicy = PlaybackStartPolicy.forceBeginning,
    this.serverId,
    this.serverTitle,
    this.qualityId,
    this.qualityLabel,
    this.voiceoverId,
    this.voiceoverLabel,
    this.playbackRouteHint,
    this.handoff,
  });

  final bool startInFullscreen;
  final PlaybackStartPolicy startPolicy;
  final String? serverId;
  final String? serverTitle;
  final String? qualityId;
  final String? qualityLabel;
  final String? voiceoverId;
  final String? voiceoverLabel;
  final PlaybackRouteHint? playbackRouteHint;
  final PlayerHandoff? handoff;
}

/// The player's window waits for the next episode. Whoever holds this opens
/// that episode in it, wherever the user is by then, or gives it up.
class PlayerHandoff {
  PlayerHandoff(this.title);

  final String title;
}

/// Set in the result of a player the user has made small.
PlayerHandoff? playerHandoffOf(Object? result) => switch (result) {
  PlayerNextEpisodeResult(:final handoff) ||
  PlayerEpisodeSelectionResult(:final handoff) => handoff,
  _ => null,
};

bool playerStartsFullscreen(Object? result) => switch (result) {
  PlayerNextEpisodeResult(:final startInFullscreen) ||
  PlayerEpisodeSelectionResult(:final startInFullscreen) => startInFullscreen,
  _ => false,
};

/// Returned by the player when the user picks a specific episode from the
/// in-player Episodes sheet. The watch page resolves [episodeHref] and opens it
/// just like choosing an episode from the addon picker.
class PlayerEpisodeSelectionResult {
  const PlayerEpisodeSelectionResult({
    required this.episodeHref,
    this.startInFullscreen = false,
    this.serverId,
    this.serverTitle,
    this.qualityId,
    this.qualityLabel,
    this.handoff,
  });

  final String episodeHref;
  final bool startInFullscreen;
  final String? serverId;
  final String? serverTitle;
  final String? qualityId;
  final String? qualityLabel;
  final PlayerHandoff? handoff;
}

class DirectPlayerRouteArgs {
  const DirectPlayerRouteArgs({
    required this.item,
    this.startInFullscreen = false,
    this.onPrepareNextEpisode,
    this.preferredPlaybackRoute,
    this.pickedFor,
    this.showTitle,
  });

  final MediaPlaybackItem item;
  final bool startInFullscreen;
  final ValueChanged<PlayerNextEpisodeResult>? onPrepareNextEpisode;
  final PlaybackRouteHint? preferredPlaybackRoute;

  /// The library title this was picked for, if [item] does not name it.
  final MediaItem? pickedFor;

  /// Shows the page of a title that only its addon knows. Others have a route.
  final void Function(NavigatorState pages)? showTitle;
}

class PlayerRouteArgs {
  const PlayerRouteArgs({
    required this.bundle,
    required this.item,
    required this.seasonNumber,
    this.startInFullscreen = false,
    this.startPosition = Duration.zero,
    this.startPolicy = PlaybackStartPolicy.resumeSaved,
    this.ignoreProgress = false,
    this.episodeSeasons = const <Season>[],
    this.initialQualityId,
    this.onPrepareNextEpisode,
    this.preferredPlaybackRoute,
  });

  final NormalizedStreamBundle bundle;
  final MediaItem item;
  final int seasonNumber;
  final bool startInFullscreen;
  final Duration startPosition;
  final PlaybackStartPolicy startPolicy;
  final bool ignoreProgress;

  /// Quality the user explicitly chose in the stream sheet, honored over the
  /// saved global preference. Null for auto-play / auto-next.
  final String? initialQualityId;
  final ValueChanged<PlayerNextEpisodeResult>? onPrepareNextEpisode;
  final PlaybackRouteHint? preferredPlaybackRoute;

  /// Full episode list (grouped into seasons) for the in-player Episodes sheet,
  /// so the user can jump to any episode without leaving the player.
  final List<Season> episodeSeasons;
}

/// The player route takes a ready item, or a stream bundle to make one from.
DirectPlayerRouteArgs? playerArgsFrom(Object? args) => switch (args) {
  DirectPlayerRouteArgs() => args,
  MediaPlaybackItem() => DirectPlayerRouteArgs(item: args),
  PlayerRouteArgs() => DirectPlayerRouteArgs(
    item: MediaPlaybackItem.fromBundle(
      args.bundle,
      args.item,
      args.seasonNumber,
      startPosition: args.startPosition,
      startPolicy: args.startPolicy,
      ignoreProgress: args.ignoreProgress,
      seasons: args.episodeSeasons,
      initialQualityId: args.initialQualityId,
    ),
    startInFullscreen: args.startInFullscreen,
    onPrepareNextEpisode: args.onPrepareNextEpisode,
    preferredPlaybackRoute: args.preferredPlaybackRoute,
  ),
  _ => null,
};

class PlayerSettings {
  const PlayerSettings({
    this.seekInterval = const Duration(seconds: 10),
    this.playbackSpeed = 1,
    this.volume = 1,
    this.lastAudibleVolume = 1,
    this.verticalStretch = false,
    this.macosEdgeToEdgeFullscreen = false,
    this.horizontalSwipeSeekEnabled = true,
    this.shrinkOnBack = true,
    this.windowWidth,
    this.preferredQuality = 'auto',
    this.preferredVoiceover = '',
    this.preferredSubtitleLanguage = '',
    this.subtitlesEnabled = true,
    this.subtitleFontSize = 22,
    this.subtitleBottomOffset = 82,
    this.subtitleDelay = Duration.zero,
    this.subtitleTextColor = 0xFFFFFFFF,
    this.subtitleHasBackground = true,
    this.subtitleBackgroundOpacity = 0.38,
    this.showSkipButtons = true,
    this.showSkipOpeningButton = true,
    this.showSkipEndingButton = true,
    this.showNextEpisodeButton = true,
    this.autoSkipOpening = false,
    this.autoSkipEnding = false,
    this.useAniSkip = true,
    this.skipMarkersSource = SkipMarkersSource.addon,
    this.autoplayNext = true,
    this.discordRpcEnabled = true,
    this.readerDiscordRpcEnabled = true,
    this.autoAnilistSync = true,
    this.debugStreamInfo = false,
    this.diagnosticsEnabled = false,
    this.playerBackend = PlayerBackend.auto,
    this.seekPreviewsEnabled = true,
    this.seekPreviewMode = SeekPreviewMode.progressive,
  });

  final Duration seekInterval;
  final double playbackSpeed;
  final double volume;

  /// Most recent non-muted volume, persisted so unmute can restore it even
  /// after a player/backend restart.
  final double lastAudibleVolume;
  final bool verticalStretch;
  final bool macosEdgeToEdgeFullscreen;
  final bool horizontalSwipeSeekEnabled;

  /// Back turns a playing stream into a small window over the app.
  final bool shrinkOnBack;

  /// Of the small player, once the user has resized it.
  final double? windowWidth;
  final String preferredQuality;
  final String preferredVoiceover;
  final String preferredSubtitleLanguage;
  final bool subtitlesEnabled;
  final double subtitleFontSize;
  final double subtitleBottomOffset;
  final Duration subtitleDelay;
  final int subtitleTextColor;
  final bool subtitleHasBackground;
  final double subtitleBackgroundOpacity;

  // Repeated TV remote steps can turn 0.58 into 0.5800000000000001.
  // Use the same percentage precision as the controls and the cloud document.
  static double normalizeSubtitleOpacity(double value) =>
      (value.clamp(0.0, 1.0) * 100).round() / 100;
  final bool showSkipButtons;
  final bool showSkipOpeningButton;
  final bool showSkipEndingButton;
  final bool showNextEpisodeButton;
  final bool autoSkipOpening;
  final bool autoSkipEnding;
  final bool useAniSkip;
  final SkipMarkersSource skipMarkersSource;
  final bool autoplayNext;
  final bool discordRpcEnabled;
  final bool readerDiscordRpcEnabled;
  final bool autoAnilistSync;
  final bool debugStreamInfo;
  final bool diagnosticsEnabled;
  final PlayerBackend playerBackend;
  final bool seekPreviewsEnabled;
  final SeekPreviewMode seekPreviewMode;

  PlayerSettings copyWith({
    Duration? seekInterval,
    double? playbackSpeed,
    double? volume,
    double? lastAudibleVolume,
    bool? verticalStretch,
    bool? macosEdgeToEdgeFullscreen,
    bool? horizontalSwipeSeekEnabled,
    bool? shrinkOnBack,
    double? windowWidth,
    String? preferredQuality,
    String? preferredVoiceover,
    String? preferredSubtitleLanguage,
    bool? subtitlesEnabled,
    double? subtitleFontSize,
    double? subtitleBottomOffset,
    Duration? subtitleDelay,
    int? subtitleTextColor,
    bool? subtitleHasBackground,
    double? subtitleBackgroundOpacity,
    bool? showSkipButtons,
    bool? showSkipOpeningButton,
    bool? showSkipEndingButton,
    bool? showNextEpisodeButton,
    bool? autoSkipOpening,
    bool? autoSkipEnding,
    bool? useAniSkip,
    SkipMarkersSource? skipMarkersSource,
    bool? autoplayNext,
    bool? discordRpcEnabled,
    bool? readerDiscordRpcEnabled,
    bool? autoAnilistSync,
    bool? debugStreamInfo,
    bool? diagnosticsEnabled,
    PlayerBackend? playerBackend,
    bool? seekPreviewsEnabled,
    SeekPreviewMode? seekPreviewMode,
  }) {
    return PlayerSettings(
      seekInterval: seekInterval ?? this.seekInterval,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      volume: volume ?? this.volume,
      lastAudibleVolume: lastAudibleVolume ?? this.lastAudibleVolume,
      verticalStretch: verticalStretch ?? this.verticalStretch,
      macosEdgeToEdgeFullscreen:
          macosEdgeToEdgeFullscreen ?? this.macosEdgeToEdgeFullscreen,
      horizontalSwipeSeekEnabled:
          horizontalSwipeSeekEnabled ?? this.horizontalSwipeSeekEnabled,
      shrinkOnBack: shrinkOnBack ?? this.shrinkOnBack,
      windowWidth: windowWidth ?? this.windowWidth,
      preferredQuality: preferredQuality ?? this.preferredQuality,
      preferredVoiceover: preferredVoiceover ?? this.preferredVoiceover,
      preferredSubtitleLanguage:
          preferredSubtitleLanguage ?? this.preferredSubtitleLanguage,
      subtitlesEnabled: subtitlesEnabled ?? this.subtitlesEnabled,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      subtitleBottomOffset: subtitleBottomOffset ?? this.subtitleBottomOffset,
      subtitleDelay: subtitleDelay ?? this.subtitleDelay,
      subtitleTextColor: subtitleTextColor ?? this.subtitleTextColor,
      subtitleHasBackground:
          subtitleHasBackground ?? this.subtitleHasBackground,
      subtitleBackgroundOpacity:
          subtitleBackgroundOpacity ?? this.subtitleBackgroundOpacity,
      showSkipButtons: showSkipButtons ?? this.showSkipButtons,
      showSkipOpeningButton:
          showSkipOpeningButton ?? this.showSkipOpeningButton,
      showSkipEndingButton: showSkipEndingButton ?? this.showSkipEndingButton,
      showNextEpisodeButton:
          showNextEpisodeButton ?? this.showNextEpisodeButton,
      autoSkipOpening: autoSkipOpening ?? this.autoSkipOpening,
      autoSkipEnding: autoSkipEnding ?? this.autoSkipEnding,
      useAniSkip: useAniSkip ?? this.useAniSkip,
      skipMarkersSource: skipMarkersSource ?? this.skipMarkersSource,
      autoplayNext: autoplayNext ?? this.autoplayNext,
      discordRpcEnabled: discordRpcEnabled ?? this.discordRpcEnabled,
      readerDiscordRpcEnabled:
          readerDiscordRpcEnabled ?? this.readerDiscordRpcEnabled,
      autoAnilistSync: autoAnilistSync ?? this.autoAnilistSync,
      debugStreamInfo: debugStreamInfo ?? this.debugStreamInfo,
      diagnosticsEnabled: diagnosticsEnabled ?? this.diagnosticsEnabled,
      playerBackend: playerBackend ?? this.playerBackend,
      seekPreviewsEnabled: seekPreviewsEnabled ?? this.seekPreviewsEnabled,
      seekPreviewMode: seekPreviewMode ?? this.seekPreviewMode,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'seekInterval': seekInterval.inSeconds,
    'playbackSpeed': playbackSpeed,
    'volume': volume,
    'lastAudibleVolume': lastAudibleVolume,
    'verticalStretch': verticalStretch,
    'macosEdgeToEdgeFullscreen': macosEdgeToEdgeFullscreen,
    'horizontalSwipeSeekEnabled': horizontalSwipeSeekEnabled,
    'shrinkOnBack': shrinkOnBack,
    'windowWidth': windowWidth,
    'preferredQuality': preferredQuality,
    'preferredVoiceover': preferredVoiceover,
    'preferredSubtitleLanguage': preferredSubtitleLanguage,
    'subtitlesEnabled': subtitlesEnabled,
    'subtitleFontSize': subtitleFontSize,
    'subtitleBottomOffset': subtitleBottomOffset,
    'subtitleDelayMs': subtitleDelay.inMilliseconds,
    'subtitleTextColor': subtitleTextColor,
    'subtitleHasBackground': subtitleHasBackground,
    'subtitleBackgroundOpacity': subtitleBackgroundOpacity,
    'showSkipButtons': showSkipButtons,
    'showSkipOpeningButton': showSkipOpeningButton,
    'showSkipEndingButton': showSkipEndingButton,
    'showNextEpisodeButton': showNextEpisodeButton,
    'autoSkipOpening': autoSkipOpening,
    'autoSkipEnding': autoSkipEnding,
    'useAniSkip': useAniSkip,
    'skipMarkersSource': skipMarkersSource.name,
    'autoplayNext': autoplayNext,
    'discordRpcEnabled': discordRpcEnabled,
    'readerDiscordRpcEnabled': readerDiscordRpcEnabled,
    'autoAnilistSync': autoAnilistSync,
    'debugStreamInfo': debugStreamInfo,
    'diagnosticsEnabled': diagnosticsEnabled,
    'playerBackend': playerBackend.name,
    'seekPreviewsEnabled': seekPreviewsEnabled,
    'seekPreviewMode': seekPreviewMode.name,
  };

  factory PlayerSettings.fromJson(Map<String, Object?> json) {
    final bool legacyShowSkipButtons = json['showSkipButtons'] as bool? ?? true;
    final double volume = ((json['volume'] as num?)?.toDouble() ?? 1)
        .clamp(0.0, 1.0)
        .toDouble();
    final double lastAudibleVolume =
        ((json['lastAudibleVolume'] as num?)?.toDouble() ??
                (volume > 0 ? volume : 1))
            .clamp(0.0, 1.0)
            .toDouble();
    return PlayerSettings(
      seekInterval: Duration(
        seconds: (json['seekInterval'] as num?)?.toInt() ?? 10,
      ),
      playbackSpeed: (json['playbackSpeed'] as num?)?.toDouble() ?? 1,
      volume: volume,
      lastAudibleVolume: lastAudibleVolume > 0 ? lastAudibleVolume : 1,
      verticalStretch: json['verticalStretch'] as bool? ?? false,
      macosEdgeToEdgeFullscreen:
          json['macosEdgeToEdgeFullscreen'] as bool? ?? false,
      horizontalSwipeSeekEnabled:
          json['horizontalSwipeSeekEnabled'] as bool? ?? true,
      shrinkOnBack: json['shrinkOnBack'] as bool? ?? true,
      windowWidth: (json['windowWidth'] as num?)?.toDouble(),
      preferredQuality: json['preferredQuality'] as String? ?? 'auto',
      preferredVoiceover: json['preferredVoiceover'] as String? ?? '',
      preferredSubtitleLanguage:
          json['preferredSubtitleLanguage'] as String? ?? '',
      subtitlesEnabled: json['subtitlesEnabled'] as bool? ?? true,
      subtitleFontSize: (json['subtitleFontSize'] as num?)?.toDouble() ?? 22,
      subtitleBottomOffset:
          (json['subtitleBottomOffset'] as num?)?.toDouble() ?? 82,
      subtitleDelay: Duration(
        milliseconds: (json['subtitleDelayMs'] as num?)?.toInt() ?? 0,
      ),
      subtitleTextColor:
          (json['subtitleTextColor'] as num?)?.toInt() ?? 0xFFFFFFFF,
      subtitleHasBackground: json['subtitleHasBackground'] as bool? ?? true,
      subtitleBackgroundOpacity: normalizeSubtitleOpacity(
        (json['subtitleBackgroundOpacity'] as num?)?.toDouble() ?? 0.38,
      ),
      showSkipButtons: legacyShowSkipButtons,
      showSkipOpeningButton:
          json['showSkipOpeningButton'] as bool? ?? legacyShowSkipButtons,
      showSkipEndingButton:
          json['showSkipEndingButton'] as bool? ?? legacyShowSkipButtons,
      showNextEpisodeButton: json['showNextEpisodeButton'] as bool? ?? true,
      autoSkipOpening: json['autoSkipOpening'] as bool? ?? false,
      autoSkipEnding: json['autoSkipEnding'] as bool? ?? false,
      useAniSkip: json['useAniSkip'] as bool? ?? true,
      skipMarkersSource: SkipMarkersSource.values.firstWhere(
        (SkipMarkersSource s) => s.name == json['skipMarkersSource'],
        orElse: () => SkipMarkersSource.addon,
      ),
      autoplayNext: json['autoplayNext'] as bool? ?? true,
      discordRpcEnabled: json['discordRpcEnabled'] as bool? ?? true,
      readerDiscordRpcEnabled: json['readerDiscordRpcEnabled'] as bool? ?? true,
      autoAnilistSync: json['autoAnilistSync'] as bool? ?? true,
      debugStreamInfo: json['debugStreamInfo'] as bool? ?? false,
      diagnosticsEnabled: json['diagnosticsEnabled'] as bool? ?? false,
      playerBackend: PlayerBackend.values.firstWhere(
        (PlayerBackend value) => value.name == json['playerBackend'],
        orElse: () => PlayerBackend.auto,
      ),
      seekPreviewsEnabled: json['seekPreviewsEnabled'] as bool? ?? true,
      seekPreviewMode: SeekPreviewMode.values.firstWhere(
        (SeekPreviewMode value) => value.name == json['seekPreviewMode'],
        orElse: () => SeekPreviewMode.progressive,
      ),
    );
  }
}

class MediaPlaybackItem {
  const MediaPlaybackItem({
    required this.id,
    required this.title,
    required this.mediaType,
    required this.servers,
    this.subtitle = '',
    this.originalTitle = '',
    this.posterUrl = '',
    this.backdropUrl = '',
    this.externalIds = const <String, String>{},
    this.seasons = const <Season>[],
    this.currentEpisodeId,
    this.skipMarkers = const SkipMarkers(),
    this.startPosition = Duration.zero,
    this.startPolicy = PlaybackStartPolicy.resumeSaved,
    this.seasonNumber = 1,
    this.episodeNumber = 1.0,
    this.episodeCount,
    this.mediaStatusLabel = '',
    this.ignoreProgress = false,
    this.initialQualityId,
    this.initialVoiceoverId,
    this.refreshStreams,
    this.contentMedia,
    this.sourceRatings = const {},
    this.classifiedUserVideo = false,
  });

  final String id;
  final String title;
  final MediaType mediaType;
  final String originalTitle;
  final String subtitle;
  final String posterUrl;
  final String backdropUrl;
  final Map<String, String> externalIds;
  final List<MediaServer> servers;
  final List<Season> seasons;
  final String? currentEpisodeId;
  final SkipMarkers skipMarkers;
  final Duration startPosition;
  final PlaybackStartPolicy startPolicy;
  final int seasonNumber;
  final double episodeNumber;
  final int? episodeCount;
  final String mediaStatusLabel;
  final bool ignoreProgress;
  final MediaItem? contentMedia;
  final Set<ContentRating> sourceRatings;
  final bool classifiedUserVideo;

  bool get canShareOnDiscord =>
      ContentSafetyPolicy.allowsPublicPresence(
        externalIds,
        sourceRatings: sourceRatings,
      ) &&
      (contentMedia == null ||
          identical(contentMedia!.externalIds, externalIds) ||
          ContentSafetyPolicy.allowsPublicPresence(contentMedia!.externalIds));

  bool allowedBy(ContentSafetyPolicy policy) =>
      (contentMedia == null ||
          (externalIds.containsKey('mirushin_offline_download_id')
              ? policy.allowsRecordedSource(contentMedia!)
              : classifiedUserVideo
              ? policy.allowsClassifiedUserVideo(contentMedia!)
              : policy.allowsSources(contentMedia!))) &&
      sourceRatings.every(policy.allowsAddonClaim);

  bool get hasRevocableContent =>
      externalIds.containsKey('mirushin_offline_download_id') ||
      (contentMedia != null &&
          ContentSafetyPolicy.current.requiresLivePlaybackPolicy(
            contentMedia!,
          )) ||
      sourceRatings.any((rating) => rating.index >= ContentRating.mature.index);

  /// Quality the user explicitly picked for this playback (id/label), which wins
  /// over the saved global preferred quality. Null falls back to the preference.
  final String? initialQualityId;

  /// Voiceover already resolved into this item's stream URLs, when applicable.
  final String? initialVoiceoverId;

  final Future<NormalizedStreamBundle> Function(bool Function() isCancelled)?
  refreshStreams;

  MediaPlaybackItem startingWith(MediaServer chosen) {
    if (!servers.contains(chosen)) throw ArgumentError('Unknown stream choice');
    if (identical(servers.first, chosen)) return this;
    return _copy(
      ignoreProgress,
      List.unmodifiable([
        chosen,
        for (final server in servers)
          if (!identical(server, chosen)) server,
      ]),
    );
  }

  MediaPlaybackItem withIgnoreProgress(bool value) =>
      value == ignoreProgress ? this : _copy(value, servers);

  MediaPlaybackItem _copy(bool value, List<MediaServer> servers) {
    return MediaPlaybackItem(
      id: id,
      title: title,
      mediaType: mediaType,
      servers: servers,
      subtitle: subtitle,
      originalTitle: originalTitle,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      externalIds: externalIds,
      seasons: seasons,
      currentEpisodeId: currentEpisodeId,
      skipMarkers: skipMarkers,
      startPosition: startPosition,
      startPolicy: startPolicy,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeCount: episodeCount,
      mediaStatusLabel: mediaStatusLabel,
      ignoreProgress: value,
      contentMedia: contentMedia,
      sourceRatings: sourceRatings,
      classifiedUserVideo: classifiedUserVideo,
      initialQualityId: initialQualityId,
      initialVoiceoverId: initialVoiceoverId,
      refreshStreams: refreshStreams,
    );
  }

  MediaPlaybackItem withStreams(NormalizedStreamBundle bundle) {
    return MediaPlaybackItem(
      id: id,
      title: title,
      mediaType: mediaType,
      servers: mediaServersFromBundle(bundle),
      subtitle: subtitle,
      originalTitle: originalTitle,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      externalIds: externalIds,
      seasons: seasons,
      currentEpisodeId: currentEpisodeId,
      skipMarkers: skipMarkers,
      startPosition: startPosition,
      startPolicy: startPolicy,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeCount: episodeCount,
      mediaStatusLabel: mediaStatusLabel,
      ignoreProgress: ignoreProgress,
      contentMedia: contentMedia,
      sourceRatings: sourceRatings,
      classifiedUserVideo: classifiedUserVideo,
      initialQualityId: initialQualityId,
      initialVoiceoverId: initialVoiceoverId,
      refreshStreams: bundle.refreshCancellable ?? refreshStreams,
    );
  }

  Episode? get currentEpisode {
    for (final Season season in seasons) {
      for (final Episode episode in season.episodes) {
        if (episode.id == currentEpisodeId) return episode;
      }
    }
    return null;
  }

  factory MediaPlaybackItem.fromBundle(
    NormalizedStreamBundle bundle,
    MediaItem item,
    int seasonNumber, {
    Duration startPosition = Duration.zero,
    PlaybackStartPolicy startPolicy = PlaybackStartPolicy.resumeSaved,
    bool ignoreProgress = false,
    List<Season> seasons = const <Season>[],
    String? initialQualityId,
    String? initialVoiceoverId,
    bool useBundleSelectedVoiceover = true,
  }) {
    final servers = mediaServersFromBundle(bundle);

    final double episodeNumber = bundle.episode.number;

    final String episodeSubtitle = bestPlayerEpisodeTitle(
      moduleTitle: bundle.episode.title,
      tvdbTitle: bundle.episode.tvdbTitle,
      metadataTitle: bundle.episode.metadataTitle,
      number: episodeNumber,
    );

    return MediaPlaybackItem(
      refreshStreams:
          bundle.refreshCancellable ??
          (bundle.refresh == null ? null : (_) => bundle.refresh!()),
      id: item.id,
      title: item.title,
      mediaType: item.type,
      originalTitle: item.originalTitle,
      subtitle: episodeSubtitle,
      posterUrl: item.posterUrl,
      backdropUrl: item.backdropUrl,
      externalIds: <String, String>{
        ...item.externalIds,
        LegacyJsNames.addonId: bundle.addonId,
        LegacyJsNames.episodeHref: bundle.episode.href,
        if (item.runtimeMinutes case final int minutes)
          'runtime_minutes': minutes.toString(),
      },
      servers: servers,
      seasons: seasons,
      currentEpisodeId: '${seasonNumber}_$episodeNumber',
      skipMarkers: _skipMarkersFromBundle(bundle),
      startPosition: startPosition,
      startPolicy: startPolicy,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeCount: _episodeCountForPlayback(item, seasonNumber),
      mediaStatusLabel: item.statusLabel,
      ignoreProgress: ignoreProgress,
      contentMedia: item,
      // Only an explicit per-playback choice (e.g. from the stream sheet) is
      // carried; the auto-play/auto-next paths pass null so the saved global
      // preferred quality still applies.
      initialQualityId: initialQualityId,
      initialVoiceoverId:
          initialVoiceoverId ??
          (useBundleSelectedVoiceover ? bundle.selectedVoiceOver?.id : null),
    );
  }
}

String playbackItemRouteKey(MediaPlaybackItem item) {
  final String addonId = item.externalIds[LegacyJsNames.addonId] ?? '';
  final String episodeHref = item.externalIds[LegacyJsNames.episodeHref] ?? '';
  return <Object?>[
    item.id,
    item.seasonNumber,
    item.episodeNumber,
    addonId,
    episodeHref,
    item.currentEpisodeId,
  ].join('|');
}

bool isSamePlaybackRouteItem(
  MediaPlaybackItem? current,
  MediaPlaybackItem routeItem,
) {
  return current != null &&
      playbackItemRouteKey(current) == playbackItemRouteKey(routeItem);
}

bool isYoutubeTrailerItem(MediaPlaybackItem item) {
  return item.externalIds['mirushin_trailer'] == 'true' ||
      (item.servers.length == 1 && item.servers.first.id == 'youtube-trailer');
}

int? _episodeCountForPlayback(MediaItem item, int seasonNumber) {
  if (item.type == MediaType.movie) {
    return 1;
  }

  final int? preservedTotal = int.tryParse(
    item.externalIds['mirushin_total_episode_count'] ?? '',
  );
  if (preservedTotal != null && preservedTotal > 0) {
    return preservedTotal;
  }

  final int? fallback = item.episodeCount;
  if (fallback != null && fallback > 0) {
    return fallback;
  }
  return null;
}

SkipMarkers _skipMarkersFromBundle(NormalizedStreamBundle bundle) {
  final int? openingStart = bundle.openingStart ?? bundle.episode.openingStart;
  final int? openingEnd = bundle.openingEnd ?? bundle.episode.openingEnd;
  final int? endingStart = bundle.endingStart ?? bundle.episode.endingStart;
  final int? endingEnd = bundle.endingEnd ?? bundle.episode.endingEnd;

  Duration? opStart;
  Duration? opEnd;
  if (openingStart != null &&
      openingEnd != null &&
      openingStart >= 0 &&
      openingEnd > openingStart) {
    opStart = Duration(seconds: openingStart);
    opEnd = Duration(seconds: openingEnd);
  }

  Duration? edStart;
  Duration? edEnd;
  if (endingStart != null &&
      endingEnd != null &&
      endingStart >= 0 &&
      endingEnd > endingStart) {
    edStart = Duration(seconds: endingStart);
    edEnd = Duration(seconds: endingEnd);
  }

  return SkipMarkers(
    openingStart: opStart,
    openingEnd: opEnd,
    endingStart: edStart,
    endingEnd: edEnd,
  );
}

SubtitleFormat _subtitleFormat(String url) {
  final String lower = url.toLowerCase();
  if (lower.contains('.vtt')) return SubtitleFormat.vtt;
  if (lower.contains('.srt')) return SubtitleFormat.srt;
  if (lower.contains('.ass') || lower.contains('.ssa')) {
    return SubtitleFormat.ass;
  }
  return SubtitleFormat.unknown;
}

class PlayerError {
  const PlayerError({
    required this.title,
    required this.message,
    this.canRetry = true,
    this.diagnostics,
  });

  final String title;
  final String message;
  final bool canRetry;
  final String? diagnostics;
}

List<MediaServer> mediaServersFromBundle(NormalizedStreamBundle bundle) {
  final StreamType streamType = streamTypeFrom(bundle.streamType);

  final List<SubtitleTrack> subtitleTracks = bundle.subtitles
      .map(
        (NormalizedSubtitle s) => SubtitleTrack(
          id: s.url,
          label: s.label.isNotEmpty ? s.label : s.language,
          url: s.url,
          language: s.language,
          format: _subtitleFormat(s.url),
          headers: s.headers,
        ),
      )
      .toList(growable: false);

  final List<VoiceOverTrack> voiceovers = bundle.availableVoiceOvers
      .map((NormalizedVoiceOver v) => VoiceOverTrack(id: v.id, label: v.label))
      .toList(growable: false);

  final String selectedServerId = bundle.selectedServer.id;

  final List<NormalizedServer> orderedServers = <NormalizedServer>[
    ...bundle.availableServers.where(
      (NormalizedServer s) => s.id == selectedServerId,
    ),
    ...bundle.availableServers.where(
      (NormalizedServer s) => s.id != selectedServerId,
    ),
  ];

  final List<MediaServer> servers = orderedServers
      .map((NormalizedServer s) {
        final List<StreamQuality> serverQualities = s.qualities
            .map(
              (NormalizedQuality q) => StreamQuality(
                id: q.label,
                label: q.label,
                url: q.streamUrl,
                headers: q.headers.isNotEmpty ? q.headers : s.headers,
              ),
            )
            .toList(growable: false);

        return MediaServer(
          id: s.id,
          name: s.title,
          voiceoverId: s.voiceoverId,
          sourceName: bundle.addonId,
          url: s.streamUrl,
          headers: s.headers.isNotEmpty ? s.headers : bundle.headers,
          streamType: streamType,
          qualities: serverQualities,
          voiceovers: voiceovers,
          subtitles: subtitleTracks,
        );
      })
      .toList(growable: false);

  return servers;
}
