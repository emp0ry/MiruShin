import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/platform/legacy_js_names.dart';
import '../../addons/domain/legacy_js_models.dart';

String? legacyJsEpisodeProgressMediaId({
  required String addonId,
  required String episodeHref,
}) {
  final String cleanAddonId = addonId.trim();
  final String cleanHref = episodeHref.trim();
  if (cleanAddonId.isEmpty || cleanHref.isEmpty) return null;
  return '${LegacyJsNames.mediaPrefix}${Uri.encodeComponent(cleanAddonId)}:'
      '${sha256.convert(utf8.encode(cleanHref))}';
}

/// Compacts the pre-2.9.2 progress identity which embedded an entire encoded
/// addon payload or URL in every SharedPreferences key. Some source payloads
/// are tens of kilobytes long, so fewer than a thousand checkpoints could make
/// NSUserDefaults exceed its platform limit and stall the app.
String compactLegacyJsEpisodeProgressMediaId(String mediaId) {
  final String value = mediaId.trim();
  if (!value.startsWith(LegacyJsNames.mediaPrefix)) return value;
  final int separator = value.indexOf(':', LegacyJsNames.mediaPrefix.length);
  if (separator <= LegacyJsNames.mediaPrefix.length ||
      separator >= value.length - 1) {
    return value;
  }
  final String encodedAddon = value.substring(
    LegacyJsNames.mediaPrefix.length,
    separator,
  );
  final String hrefOrHash = value.substring(separator + 1);
  if (RegExp(r'^[0-9a-f]{64}$').hasMatch(hrefOrHash)) return value;
  try {
    return legacyJsEpisodeProgressMediaId(
          addonId: Uri.decodeComponent(encodedAddon),
          episodeHref: Uri.decodeComponent(hrefOrHash),
        ) ??
        value;
  } on FormatException {
    return value;
  }
}

class NormalizedServer {
  const NormalizedServer({
    required this.id,
    required this.title,
    required this.streamUrl,
    this.headers = const <String, String>{},
    this.voiceoverId,
    this.qualities = const <NormalizedQuality>[],
  });

  final String id;
  final String title;
  final String streamUrl;
  final Map<String, String> headers;
  final String? voiceoverId;
  final List<NormalizedQuality> qualities;
}

class NormalizedVoiceOver {
  const NormalizedVoiceOver({required this.id, required this.label});

  final String id;
  final String label;
}

class NormalizedQuality {
  const NormalizedQuality({
    required this.label,
    required this.streamUrl,
    this.headers = const <String, String>{},
  });

  final String label;
  final String streamUrl;
  final Map<String, String> headers;
}

class EpisodeProgress {
  const EpisodeProgress({
    required this.positionSeconds,
    this.durationSeconds,
    required this.updatedAt,
    this.completed = false,
  });

  final int positionSeconds;
  final int? durationSeconds;
  final DateTime updatedAt;
  // True once the episode reaches the watched threshold. This is deliberately
  // separate from real EOF: positionSeconds resets only after confirmed end.
  final bool completed;

  double get fraction {
    final int? d = durationSeconds;
    if (d == null || d <= 0) {
      return 0;
    }
    return (positionSeconds / d).clamp(0.0, 1.0);
  }

  bool get isWatched => completed || fraction >= 0.85;
  bool get isStarted => completed || fraction > 0.02;

  factory EpisodeProgress.fromJson(Map<String, dynamic> json) {
    return EpisodeProgress(
      positionSeconds: _int(json['positionSeconds']),
      durationSeconds: _nullableInt(json['durationSeconds']),
      updatedAt: _date(json['updatedAt']) ?? DateTime.now(),
      completed: json['completed'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'positionSeconds': positionSeconds,
      if (durationSeconds != null) 'durationSeconds': durationSeconds,
      'updatedAt': updatedAt.toIso8601String(),
      if (completed) 'completed': true,
    };
  }

  static int _int(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.round();
    }
    if (value is String) {
      return int.tryParse(value) ?? 0;
    }
    return 0;
  }

  static int? _nullableInt(Object? value) {
    if (value == null) {
      return null;
    }
    final int v = _int(value);
    return v == 0 ? null : v;
  }

  static DateTime? _date(Object? value) {
    if (value is DateTime) {
      return value;
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }
}

class NormalizedSubtitle {
  const NormalizedSubtitle({
    required this.url,
    required this.language,
    required this.label,
    this.headers = const <String, String>{},
  });

  final String url;
  final String language;
  final String label;
  final Map<String, String> headers;
}

class NormalizedStreamBundle {
  const NormalizedStreamBundle({
    required this.addonId,
    required this.episode,
    required this.selectedServer,
    required this.availableServers,
    this.selectedVoiceOver,
    this.availableVoiceOvers = const <NormalizedVoiceOver>[],
    this.selectedQuality,
    this.availableQualities = const <NormalizedQuality>[],
    this.subtitles = const <NormalizedSubtitle>[],
    this.headers = const <String, String>{},
    this.streamType = '',
    this.openingStart,
    this.openingEnd,
    this.endingStart,
    this.endingEnd,
    this.refresh,
    this.refreshCancellable,
  });

  final String addonId;
  final LegacyJsEpisode episode;
  final NormalizedServer selectedServer;
  final List<NormalizedServer> availableServers;
  final NormalizedVoiceOver? selectedVoiceOver;
  final List<NormalizedVoiceOver> availableVoiceOvers;
  final NormalizedQuality? selectedQuality;
  final List<NormalizedQuality> availableQualities;
  final List<NormalizedSubtitle> subtitles;
  final Map<String, String> headers;
  final String streamType;
  final int? openingStart;
  final int? openingEnd;
  final int? endingStart;
  final int? endingEnd;
  final Future<NormalizedStreamBundle> Function()? refresh;
  final Future<NormalizedStreamBundle> Function(bool Function() isCancelled)?
  refreshCancellable;

  String get activeUrl =>
      selectedQuality?.streamUrl ?? selectedServer.streamUrl;

  NormalizedStreamBundle withServer(NormalizedServer s) =>
      NormalizedStreamBundle(
        addonId: addonId,
        episode: episode,
        selectedServer: s,
        availableServers: availableServers,
        selectedVoiceOver:
            s.voiceoverId == null &&
                !availableServers.any((server) => server.voiceoverId != null)
            ? selectedVoiceOver
            : availableVoiceOvers
                  .where((v) => v.id == s.voiceoverId)
                  .firstOrNull,
        availableVoiceOvers: availableVoiceOvers,
        selectedQuality: s.qualities.isNotEmpty ? s.qualities.first : null,
        availableQualities: s.qualities,
        subtitles: subtitles,
        headers: s.headers.isNotEmpty ? s.headers : headers,
        streamType: streamType,
        openingStart: openingStart,
        openingEnd: openingEnd,
        endingStart: endingStart,
        endingEnd: endingEnd,
        refresh: refresh,
        refreshCancellable: refreshCancellable,
      );

  NormalizedStreamBundle withVoiceOver(NormalizedVoiceOver? vo) =>
      NormalizedStreamBundle(
        addonId: addonId,
        episode: episode,
        selectedServer: selectedServer,
        availableServers: availableServers,
        selectedVoiceOver: vo,
        availableVoiceOvers: availableVoiceOvers,
        selectedQuality: selectedQuality,
        availableQualities: availableQualities,
        subtitles: subtitles,
        headers: headers,
        streamType: streamType,
        openingStart: openingStart,
        openingEnd: openingEnd,
        endingStart: endingStart,
        endingEnd: endingEnd,
        refresh: refresh,
        refreshCancellable: refreshCancellable,
      );

  NormalizedStreamBundle withQuality(NormalizedQuality? q) =>
      NormalizedStreamBundle(
        addonId: addonId,
        episode: episode,
        selectedServer: selectedServer,
        availableServers: availableServers,
        selectedVoiceOver: selectedVoiceOver,
        availableVoiceOvers: availableVoiceOvers,
        selectedQuality: q,
        availableQualities: availableQualities,
        subtitles: subtitles,
        headers: headers,
        streamType: streamType,
        openingStart: openingStart,
        openingEnd: openingEnd,
        endingStart: endingStart,
        endingEnd: endingEnd,
        refresh: refresh,
        refreshCancellable: refreshCancellable,
      );

  NormalizedStreamBundle withRefresh(
    Future<NormalizedStreamBundle> Function() cb,
  ) => NormalizedStreamBundle(
    addonId: addonId,
    episode: episode,
    selectedServer: selectedServer,
    availableServers: availableServers,
    selectedVoiceOver: selectedVoiceOver,
    availableVoiceOvers: availableVoiceOvers,
    selectedQuality: selectedQuality,
    availableQualities: availableQualities,
    subtitles: subtitles,
    headers: headers,
    streamType: streamType,
    openingStart: openingStart,
    openingEnd: openingEnd,
    endingStart: endingStart,
    endingEnd: endingEnd,
    refresh: cb,
    refreshCancellable: refreshCancellable,
  );
}
