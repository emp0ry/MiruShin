import '../../../core/platform/legacy_js_names.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/domain/legacy_js_models.dart';

/// Who controls global playback. The room creator is always [host] for the
/// room's lifetime; everyone else is a [guest] that only receives and applies
/// the host's playback state.
enum WatchPartyRole { host, guest }

/// The existing peer-to-peer connection remains the default. A relay is used
/// only when the host explicitly selects and configures one.
enum WatchPartyConnectionMode { defaultConnection, selfHostedRelay }

class WatchPartyParticipant {
  const WatchPartyParticipant({
    required this.id,
    required this.role,
    required this.connected,
    this.joinedAt,
  });

  final String id;
  final WatchPartyRole role;
  final bool connected;
  final DateTime? joinedAt;

  factory WatchPartyParticipant.fromJson(Map<String, dynamic> json) {
    return WatchPartyParticipant(
      id: '${json['participantId'] ?? json['id'] ?? ''}',
      role: json['role'] == 'host' ? WatchPartyRole.host : WatchPartyRole.guest,
      connected: json['connected'] != false,
      joinedAt: DateTime.tryParse('${json['connectedAt'] ?? ''}'),
    );
  }
}

/// Lifecycle of the pairing + P2P connection. [signaling] covers the Worker
/// handshake; [connected] means the DataChannel is open and sync flows P2P.
enum WatchPartyConnectionStatus {
  idle,
  signaling,
  connecting,
  connected,
  reconnecting,
  closed,
  error,
}

/// The kinds of messages exchanged over the WebRTC DataChannel once paired.
enum WatchPartyEventType {
  play,
  pause,
  seek,
  speed,
  sourceChanged,
  streamChangeRequested,
  episodeChanged,
  positionSync,
  helloRequest,
  stateSnapshot,
  permissionsChanged,
}

WatchPartyEventType _eventTypeFromName(String value) {
  for (final WatchPartyEventType type in WatchPartyEventType.values) {
    if (type.name == value) return type;
  }
  return WatchPartyEventType.positionSync;
}

/// Local display labels and menu choices are never sent to the relay.
class PartyStreamChoice {
  const PartyStreamChoice(
    this.key,
    this.label, {
    this.serverId,
    this.voiceoverId,
  });
  final String key;
  final String label;
  final String? serverId;
  final String? voiceoverId;
}

/// Everything a guest needs to re-resolve the same episode/source *locally*
/// through its own addon. No stream URL is shared; the guest runs the
/// resolver itself so tokenized/expiring URLs stay valid per client.
class SourceDescriptor {
  const SourceDescriptor({
    required this.mediaId,
    required this.title,
    required this.originalTitle,
    required this.posterUrl,
    required this.backdropUrl,
    required this.mediaType,
    required this.externalIds,
    required this.legacyJsAddonId,
    this.legacyJsAddonFingerprint,
    required this.legacyJsEpisodeHref,
    required this.seasonNumber,
    required this.episodeNumber,
    this.streamKey,
    this.serverId,
    this.voiceoverId,
    this.qualityId,
    this.episodeCount,
  });

  final String mediaId;
  final String title;
  final String originalTitle;
  final String posterUrl;
  final String backdropUrl;
  final MediaType mediaType;
  final Map<String, String> externalIds;
  final String legacyJsAddonId;
  final String? legacyJsAddonFingerprint;
  final String legacyJsEpisodeHref;
  final int seasonNumber;
  final double episodeNumber;
  final String? streamKey;
  final String? serverId;
  final String? voiceoverId;
  final String? qualityId;
  final int? episodeCount;

  SourceDescriptor withAddonId(String id) => _copy(id);

  SourceDescriptor withStream(PartyStreamChoice choice) =>
      _copy(legacyJsAddonId, choice);

  SourceDescriptor _copy(String id, [PartyStreamChoice? choice]) {
    if (id == legacyJsAddonId && choice == null) return this;
    return SourceDescriptor(
      mediaId: mediaId,
      title: title,
      originalTitle: originalTitle,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      mediaType: mediaType,
      externalIds: {...externalIds, LegacyJsNames.addonId: id},
      legacyJsAddonId: id,
      legacyJsAddonFingerprint: legacyJsAddonFingerprint,
      legacyJsEpisodeHref: legacyJsEpisodeHref,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      streamKey: choice?.key ?? streamKey,
      serverId: choice == null ? serverId : choice.serverId,
      voiceoverId: choice == null ? voiceoverId : choice.voiceoverId,
      qualityId: qualityId,
      episodeCount: episodeCount,
    );
  }

  bool sameEpisodeAs(SourceDescriptor? other) {
    if (other == null) return false;
    return _sameMediaAs(other) &&
        legacyJsAddonId == other.legacyJsAddonId &&
        _normalizeEpisodeHref(legacyJsEpisodeHref) ==
            _normalizeEpisodeHref(other.legacyJsEpisodeHref) &&
        seasonNumber == other.seasonNumber &&
        episodeNumber == other.episodeNumber;
  }

  bool _sameMediaAs(SourceDescriptor other) {
    if (mediaType != other.mediaType) return false;
    if (mediaId == other.mediaId) return true;
    for (final String key in const <String>[
      'anilist',
      'mal',
      'shikimori',
      'tmdb',
    ]) {
      final String left = externalIds[key]?.trim() ?? '';
      final String right = other.externalIds[key]?.trim() ?? '';
      if (left.isNotEmpty && left == right) return true;
    }
    return false;
  }

  bool sameSelectionAs(SourceDescriptor? other) {
    return sameStreamAs(other) && qualityId == other?.qualityId;
  }

  /// The shared stream choice. Quality is deliberately excluded because each
  /// watch-party device may change quality independently after the first sync.
  bool sameStreamAs(SourceDescriptor? other) {
    if (!sameEpisodeAs(other) || other == null) return false;
    if (streamKey != null || other.streamKey != null) {
      return streamKey == other.streamKey;
    }
    return serverId == other.serverId && voiceoverId == other.voiceoverId;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mediaId': mediaId,
    'title': title,
    'originalTitle': originalTitle,
    'posterUrl': posterUrl,
    'backdropUrl': backdropUrl,
    'mediaType': mediaType.name,
    'externalIds': externalIds,
    LegacyJsNames.partyAddonId: legacyJsAddonId,
    if (legacyJsAddonFingerprint != null)
      LegacyJsNames.partyAddonFingerprint: legacyJsAddonFingerprint,
    LegacyJsNames.partyEpisodeHref: legacyJsEpisodeHref,
    'seasonNumber': seasonNumber,
    'episodeNumber': episodeNumber,
    if (streamKey != null) 'streamKey': streamKey,
    if (serverId != null) 'serverId': serverId,
    if (voiceoverId != null) 'voiceoverId': voiceoverId,
    if (qualityId != null) 'qualityId': qualityId,
    if (episodeCount != null) 'episodeCount': episodeCount,
  };

  factory SourceDescriptor.fromJson(Map<String, dynamic> json) {
    final Object? rawIds = json['externalIds'];
    final Map<String, String> ids = <String, String>{};
    if (rawIds is Map) {
      rawIds.forEach((Object? key, Object? value) {
        if (key != null && value != null) ids['$key'] = '$value';
      });
    }
    MediaType type = MediaType.anime;
    for (final MediaType t in MediaType.values) {
      if (t.name == json['mediaType']) {
        type = t;
        break;
      }
    }
    return SourceDescriptor(
      mediaId: '${json['mediaId'] ?? ''}',
      title: '${json['title'] ?? ''}',
      originalTitle: '${json['originalTitle'] ?? ''}',
      posterUrl: '${json['posterUrl'] ?? ''}',
      backdropUrl: '${json['backdropUrl'] ?? ''}',
      mediaType: type,
      externalIds: ids,
      legacyJsAddonId: '${json[LegacyJsNames.partyAddonId] ?? ''}',
      legacyJsAddonFingerprint:
          json[LegacyJsNames.partyAddonFingerprint] is String
          ? json[LegacyJsNames.partyAddonFingerprint] as String
          : null,
      legacyJsEpisodeHref: '${json[LegacyJsNames.partyEpisodeHref] ?? ''}',
      seasonNumber: (json['seasonNumber'] as num?)?.toInt() ?? 1,
      episodeNumber: (json['episodeNumber'] as num?)?.toDouble() ?? 1.0,
      streamKey: json['streamKey'] as String?,
      serverId: json['serverId'] as String?,
      voiceoverId: json['voiceoverId'] as String?,
      qualityId: json['qualityId'] as String?,
      episodeCount: (json['episodeCount'] as num?)?.toInt(),
    );
  }
}

String _normalizeEpisodeHref(String value) {
  final String trimmed = value.trim();
  final Uri? uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) {
    return trimmed.replaceFirst(RegExp(r'/+$'), '');
  }
  return uri
      .replace(
        scheme: uri.scheme.toLowerCase(),
        host: uri.host.toLowerCase(),
        path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
        fragment: '',
      )
      .toString();
}

class WatchPartyPermissions {
  const WatchPartyPermissions({
    this.canControlPlayback = false,
    this.canSeek = false,
    this.canChangeSpeed = false,
    this.canChangeStream = false,
  });

  final bool canControlPlayback;
  final bool canSeek;
  final bool canChangeSpeed;
  final bool canChangeStream;

  WatchPartyPermissions copyWith({
    bool? canControlPlayback,
    bool? canSeek,
    bool? canChangeSpeed,
    bool? canChangeStream,
  }) {
    return WatchPartyPermissions(
      canControlPlayback: canControlPlayback ?? this.canControlPlayback,
      canSeek: canSeek ?? this.canSeek,
      canChangeSpeed: canChangeSpeed ?? this.canChangeSpeed,
      canChangeStream: canChangeStream ?? this.canChangeStream,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'canControlPlayback': canControlPlayback,
    'canSeek': canSeek,
    'canChangeSpeed': canChangeSpeed,
    'canChangeStream': canChangeStream,
  };

  factory WatchPartyPermissions.fromJson(Map<String, dynamic> json) {
    return WatchPartyPermissions(
      canControlPlayback: json['canControlPlayback'] == true,
      canSeek: json['canSeek'] == true,
      canChangeSpeed: json['canChangeSpeed'] == true,
      canChangeStream: json['canChangeStream'] == true,
    );
  }

  static const WatchPartyPermissions locked = WatchPartyPermissions();
}

/// Maximum plausible in-flight age used for position extrapolation. Host and
/// guest wall clocks are not guaranteed to agree, so a larger delta is treated
/// as clock skew instead of advancing the guest toward the end of the video.
const Duration maxWatchPartyEventTransit = Duration(seconds: 5);

/// A single sync message. [sentAt] is used only for short, plausible network
/// transit; cross-device wall-clock skew must never become playback progress.
class WatchPartyEvent {
  WatchPartyEvent({
    required this.type,
    int? sentAt,
    this.epoch,
    this.sequence,
    this.playbackRequestId,
    this.advancing,
    this.position = Duration.zero,
    this.speed = 1.0,
    this.isPlaying = false,
    this.temporarySpeedActive = false,
    this.sourceRevision,
    this.buffering,
    this.waiting,
    this.source,
    this.permissions,
  }) : sentAt = sentAt ?? DateTime.now().millisecondsSinceEpoch;

  final WatchPartyEventType type;
  final int sentAt;
  final String? epoch;
  final int? sequence;
  // Optional v1 field. The host echoes a guest's command ID in its response.
  final String? playbackRequestId;
  final bool? advancing;

  WatchPartyEvent ordered(String session, int number, int revision) =>
      WatchPartyEvent(
        type: type,
        sentAt: sentAt,
        epoch: session,
        sequence: number,
        playbackRequestId: playbackRequestId,
        advancing: advancing,
        sourceRevision: sourceRevision ?? revision,
        position: position,
        speed: speed,
        isPlaying: isPlaying,
        temporarySpeedActive: temporarySpeedActive,
        source: source,
        permissions: permissions,
        waiting: waiting,
        buffering: buffering,
      );
  final Duration position;
  final double speed;
  final bool isPlaying;
  final bool temporarySpeedActive;
  // Optional v1 extension. Only helloRequest carries a guest's own readiness.
  final int? sourceRevision;
  final bool? buffering;
  final bool? waiting;
  final SourceDescriptor? source;
  final WatchPartyPermissions? permissions;

  Duration expectedPositionAt(int nowMillisecondsSinceEpoch) {
    if (!isPlaying || advancing == false) return position;
    final int elapsedMs = nowMillisecondsSinceEpoch - sentAt;
    if (elapsedMs <= 0 ||
        elapsedMs > maxWatchPartyEventTransit.inMilliseconds) {
      return position;
    }
    final int advancedMs = (elapsedMs * speed).round();
    return position + Duration(milliseconds: advancedMs);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type.name,
    'sentAt': sentAt,
    if (epoch != null) 'epoch': epoch,
    if (sequence != null) 'sequence': sequence,
    if (playbackRequestId != null) 'playbackRequestId': playbackRequestId,
    if (advancing != null) 'advancing': advancing,
    'positionMs': position.inMilliseconds,
    'speed': speed,
    'isPlaying': isPlaying,
    'temporarySpeedActive': temporarySpeedActive,
    if (sourceRevision != null) 'sourceRevision': sourceRevision,
    if (buffering != null) 'buffering': buffering,
    if (waiting != null) 'waiting': waiting,
    if (source != null) 'source': source!.toJson(),
    if (permissions != null) 'permissions': permissions!.toJson(),
  };

  factory WatchPartyEvent.fromJson(Map<String, dynamic> json) {
    final Object? rawSource = json['source'];
    final Object? rawPermissions = json['permissions'];
    return WatchPartyEvent(
      type: _eventTypeFromName('${json['type']}'),
      sentAt: (json['sentAt'] as num?)?.toInt(),
      epoch: json['epoch'] as String?,
      sequence: json['sequence'] as int?,
      playbackRequestId: switch (json['playbackRequestId']) {
        final String id
            when id.length == 36 && RegExp(r'^[0-9a-f-]+$').hasMatch(id) =>
          id,
        _ => null,
      },
      advancing: json['advancing'] as bool?,
      position: Duration(
        milliseconds: (json['positionMs'] as num?)?.toInt() ?? 0,
      ),
      speed: (json['speed'] as num?)?.toDouble() ?? 1.0,
      isPlaying: json['isPlaying'] == true,
      temporarySpeedActive: json['temporarySpeedActive'] == true,
      sourceRevision: json['sourceRevision'] is int
          ? json['sourceRevision'] as int
          : null,
      buffering: json['buffering'] is bool ? json['buffering'] as bool : null,
      waiting: json['waiting'] is bool ? json['waiting'] as bool : null,
      source: rawSource is Map<String, dynamic>
          ? SourceDescriptor.fromJson(rawSource)
          : null,
      permissions: rawPermissions is Map
          ? WatchPartyPermissions.fromJson(
              rawPermissions.map(
                (Object? key, Object? value) => MapEntry('$key', value),
              ),
            )
          : null,
    );
  }
}

/// A local Legacy Web offer. Never serialized into a room event.
class WatchPartyDirectPlaybackOffer {
  const WatchPartyDirectPlaybackOffer(this.addon, this.media, this.host);

  final LegacyJsInstalledAddon addon;
  final MediaItem media;
  final String host;
}

/// Immutable UI-facing state of the current watch party.
class WatchPartyRoomState {
  const WatchPartyRoomState({
    this.roomCode,
    this.role,
    this.status = WatchPartyConnectionStatus.idle,
    this.peerConnected = false,
    this.lastError,
    this.directPlayback,
    this.permissions = WatchPartyPermissions.locked,
    this.connectionMode = WatchPartyConnectionMode.defaultConnection,
    this.relayUrl,
    this.inviteUrl,
    this.participants = const <WatchPartyParticipant>[],
    this.hostConnected = true,
    this.waiting = false,
    this.personalStreamKey,
    this.streams = const [],
  });

  final String? roomCode;
  final WatchPartyRole? role;
  final WatchPartyConnectionStatus status;
  final bool peerConnected;
  final String? lastError;
  final WatchPartyDirectPlaybackOffer? directPlayback;
  final WatchPartyPermissions permissions;
  final WatchPartyConnectionMode connectionMode;
  final String? relayUrl;
  final String? inviteUrl;
  final List<WatchPartyParticipant> participants;
  final bool hostConnected;
  final bool waiting;
  final String? personalStreamKey;
  final List<PartyStreamChoice> streams;

  bool get isActive =>
      role != null && status != WatchPartyConnectionStatus.idle;
  bool get isHost => role == WatchPartyRole.host;
  bool get isGuest => role == WatchPartyRole.guest;
  bool get isConnected => status == WatchPartyConnectionStatus.connected;

  WatchPartyRoomState copyWith({
    String? roomCode,
    WatchPartyRole? role,
    WatchPartyConnectionStatus? status,
    bool? peerConnected,
    String? lastError,
    WatchPartyDirectPlaybackOffer? directPlayback,
    WatchPartyPermissions? permissions,
    WatchPartyConnectionMode? connectionMode,
    String? relayUrl,
    String? inviteUrl,
    List<WatchPartyParticipant>? participants,
    bool? hostConnected,
    bool? waiting,
    String? personalStreamKey,
    bool followHost = false,
    List<PartyStreamChoice>? streams,
    bool clearError = false,
    bool clearRoomCode = false,
  }) {
    return WatchPartyRoomState(
      roomCode: clearRoomCode ? null : roomCode ?? this.roomCode,
      role: role ?? this.role,
      status: status ?? this.status,
      peerConnected: peerConnected ?? this.peerConnected,
      lastError: clearError ? null : lastError ?? this.lastError,
      directPlayback:
          clearError ||
              (status != null && status != WatchPartyConnectionStatus.connected)
          ? null
          : lastError == null
          ? this.directPlayback
          : directPlayback,
      permissions: permissions ?? this.permissions,
      connectionMode: connectionMode ?? this.connectionMode,
      relayUrl: relayUrl ?? this.relayUrl,
      inviteUrl: inviteUrl ?? this.inviteUrl,
      participants: participants ?? this.participants,
      hostConnected: hostConnected ?? this.hostConnected,
      waiting: waiting ?? this.waiting,
      personalStreamKey: followHost
          ? null
          : personalStreamKey ?? this.personalStreamKey,
      streams: streams ?? this.streams,
    );
  }

  static const WatchPartyRoomState idle = WatchPartyRoomState();
}
