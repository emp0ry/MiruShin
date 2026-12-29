import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/diagnostics/player_diagnostics.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../player/application/playback_controller.dart';
import '../../player/engine/player_engine.dart';
import '../data/default_watch_party_transport.dart';
import '../data/self_hosted_relay_transport.dart';
import '../data/signaling_service.dart';
import '../data/watch_party_transport.dart';
import '../data/webrtc_sync_service.dart';
import '../domain/party_sync.dart';
import '../domain/watch_party_models.dart';
import '../domain/watch_party_qr.dart';
import 'party_stream_preferences.dart';
import 'watch_party_connection_settings.dart';
import 'watch_party_guest_resolver.dart';
import 'watch_party_source_descriptor.dart';

final watchPartyProvider =
    NotifierProvider<WatchPartyController, WatchPartyRoomState>(
      WatchPartyController.new,
    );

class WatchPartySourceApplyPolicy {
  const WatchPartySourceApplyPolicy({
    required this.shouldApply,
    required this.forceReload,
    required this.syncInitialQuality,
  });

  final bool shouldApply;
  final bool forceReload;
  final bool syncInitialQuality;
}

WatchPartySourceApplyPolicy watchPartySourceApplyPolicy({
  required WatchPartyConnectionMode connectionMode,
  required SourceDescriptor descriptor,
  required SourceDescriptor? lastAppliedSource,
  required WatchPartyEventType eventType,
  required bool hasPendingGuestStreamRequest,
}) {
  // Keep both transports on the same stream semantics. Quality is local after
  // the initial selection and never turns a snapshot into a source reload.
  switch (connectionMode) {
    case WatchPartyConnectionMode.defaultConnection:
    case WatchPartyConnectionMode.selfHostedRelay:
      return WatchPartySourceApplyPolicy(
        shouldApply:
            hasPendingGuestStreamRequest ||
            eventType == WatchPartyEventType.stateSnapshot ||
            !descriptor.sameStreamAs(lastAppliedSource),
        forceReload: hasPendingGuestStreamRequest,
        syncInitialQuality: lastAppliedSource == null,
      );
  }
}

/// Orchestrates the whole watch party: the Worker pairing handshake, the P2P
/// WebRTC connection, and the bridge between [PlaybackController] and the peer.
/// The host broadcasts global playback changes (it implements [PlaybackSyncSink]);
/// the guest applies them with timestamp-based drift correction.
class WatchPartyController extends Notifier<WatchPartyRoomState>
    with WidgetsBindingObserver
    implements PlaybackSyncSink {
  WatchPartyController({Stopwatch? stopwatch})
    : _clock = (stopwatch ?? Stopwatch())..start();

  final _preferences = PartyStreamPreferences();
  final _waitGroup = PartyWaitGroup();
  final _buffer = PartyBufferMonitor();
  final _drift = PartyDriftMonitor();
  final _order = PartyMessageOrder();
  final _progress = PartyProgress();
  String _epoch = const Uuid().v4();
  int _sequence = 0;
  int _seekGeneration = 0;
  bool _awaitingSnapshot = false;
  bool _moving = true;
  bool _consistent = true;
  bool _confirmedMovement = false;
  bool _probing = false;
  Duration? _lastRefresh;
  final _legacySeek = <String, (int, int)>{};

  void _requestSnapshot() {
    _pendingPlayback = null;
    _awaitingSnapshot = true;
    _drift.reset();
    _progress.reset();
    _lastRefresh = _clock.elapsed;
    _send(WatchPartyEvent(type: WatchPartyEventType.helloRequest));
  }

  void _note(String reason, Duration position, {int? sequence}) {
    PlayerDiagnostics.instance.record('party.sync', {
      'reason': reason,
      'targetMs': position.inMilliseconds,
      'positionMs': ref
          .read(playbackControllerProvider.notifier)
          .currentEnginePosition
          .inMilliseconds,
      'revision': _sourceRevision,
      'sequence': ?sequence,
    });
  }

  final Stopwatch _clock;
  Timer? _syncTimer;
  Duration? _lastCorrection;
  Duration? _pauseMismatchSince;
  bool _alignOnPause = false;
  Duration? _announcedPause;
  Duration _receivedAt = Duration.zero;
  Duration _anchor = Duration.zero;
  WatchPartyEvent? _timeline;
  // The room selection can differ from the host’s own player.
  SourceDescriptor? _hostSource;
  PartyStreamChoice? _personal;
  String? _scope;
  int _request = 0;
  int _sourceRevision = 0;
  bool _supportsWaiting = false;
  bool _autoResume = false;
  ({String id, Duration sent, bool playing})? _pendingPlayback;
  bool? _deferredGuestPlayback;
  bool _releaseAfterSeek = false;
  bool? _lastReport;
  bool _retrying = false;
  bool _correcting = false;
  bool _sourceFailed = false;
  bool _loadingSource = false;
  static const Duration _initialSignalingPoll = Duration(seconds: 1);
  static const Duration _maxSignalingPoll = Duration(seconds: 8);
  static const Duration _pairingTimeout = Duration(seconds: 60);
  static const Duration _heartbeat = Duration(seconds: 1);
  static const int _maxHostAnswerFetches = 2;

  SignalingService? _signaling;
  WebRtcSyncService? _webrtc;
  WatchPartyGuestResolver? _resolver;

  WatchPartyTransport? _transport;
  StreamSubscription<WatchPartyIncomingMessage>? _messageSub;
  StreamSubscription<WatchPartyTransportUpdate>? _connectionSub;
  StreamSubscription<List<WatchPartyParticipant>>? _participantsSub;

  Timer? _pollTimer;
  Timer? _pairingTimeoutTimer;
  Timer? _heartbeatTimer;
  Timer? _finalizeTimer;

  String? _code;
  Duration _nextSignalingPoll = _initialSignalingPoll;
  int _hostAnswerFetches = 0;
  bool _remoteAnswerSet = false;
  bool _signalingDone = false;
  // Latest source descriptor the guest applied, to avoid redundant reloads.
  SourceDescriptor? _lastAppliedSource;
  SourceDescriptor? _pendingGuestStreamRequest;

  @override
  WatchPartyRoomState build() {
    WidgetsBinding.instance.addObserver(this);
    ref.onDispose(_teardown);
    return WatchPartyRoomState.idle;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumeRelay());
    }
  }

  Future<void> _resumeRelay() async {
    final transport = _transport;
    if (transport == null) return;
    _drift.reset();
    _progress.reset();
    if (!_buffer.stalled) _buffer.reset();
    await transport.resume();
    if (!ref.mounted || transport != _transport || !state.isConnected) return;
    if (state.isGuest) {
      _lastReport = null;
      _requestSnapshot();
    } else if (state.isHost) {
      _send(_snapshotEvent());
    }
  }

  // Public API

  /// Host: create a room and wait for a guest to pair.
  Future<void> createRoom() async {
    final WatchPartyConnectionSettings settings = await ref.read(
      watchPartyConnectionSettingsProvider.future,
    );
    if (settings.mode == WatchPartyConnectionMode.selfHostedRelay) {
      await _createRelayRoom(settings);
      return;
    }
    if (state.isActive) await leave();
    _resetSignalingState();
    state = const WatchPartyRoomState(
      role: WatchPartyRole.host,
      status: WatchPartyConnectionStatus.signaling,
    );

    final SignalingService signaling = SignalingService();
    final WebRtcSyncService webrtc = WebRtcSyncService();
    _signaling = signaling;
    _webrtc = webrtc;
    _resolver = WatchPartyGuestResolver(ref);
    _setCurrentPartyProgressIgnored(false);
    _bindWebrtc(webrtc, role: WatchPartyRole.host);

    try {
      final Map<String, dynamic> offer = await webrtc.createOffer();
      final String code = await signaling.createRoom(offer);
      _code = code;
      state = state.copyWith(roomCode: code);
      _startHostPolling();
    } on Object catch (error) {
      _fail('Could not create room: $error', deleteRoom: true);
    }
  }

  /// Guest: join an existing room by [code].
  Future<void> joinRoom(String rawCode) async {
    final String code = rawCode.trim().toUpperCase();
    if (code.length != 6) {
      state = const WatchPartyRoomState(
        role: WatchPartyRole.guest,
        status: WatchPartyConnectionStatus.error,
        lastError: 'Enter a valid 6-character room code.',
      );
      return;
    }
    if (state.isActive) await leave();
    _resetSignalingState();
    state = WatchPartyRoomState(
      role: WatchPartyRole.guest,
      status: WatchPartyConnectionStatus.signaling,
      roomCode: code,
    );

    final SignalingService signaling = SignalingService();
    final WebRtcSyncService webrtc = WebRtcSyncService();
    _signaling = signaling;
    _webrtc = webrtc;
    _resolver = WatchPartyGuestResolver(ref);
    _code = code;
    _bindWebrtc(webrtc, role: WatchPartyRole.guest);
    _lockGuestPlayback();

    try {
      final Map<String, dynamic>? offer = await signaling.fetchOffer(code);
      if (offer == null) {
        _fail('Room not found or expired.');
        return;
      }
      final Map<String, dynamic> answer = await webrtc.createAnswer(offer);
      await signaling.postAnswer(code, answer);
      state = state.copyWith(status: WatchPartyConnectionStatus.connecting);
      _startPairingDeadline(
        'Could not connect within 60 seconds. Ask the host for a fresh code.',
        deleteRoom: false,
      );
    } on Object catch (error) {
      _fail('Could not join room: $error');
    }
  }

  Future<void> joinInvite(WatchPartyInvite invite) async {
    if (!invite.isRelay) {
      await joinRoom(invite.roomId);
      return;
    }
    final Uri? relay = invite.relayUrl;
    final String? joinToken = invite.joinToken;
    if (relay == null || joinToken == null) {
      _fail('Invalid relay invite.');
      return;
    }
    if (state.isActive) await leave();
    _resetSignalingState();
    state = WatchPartyRoomState(
      role: WatchPartyRole.guest,
      status: WatchPartyConnectionStatus.connecting,
      roomCode: invite.roomId,
      connectionMode: WatchPartyConnectionMode.selfHostedRelay,
      relayUrl: relay.toString(),
      inviteUrl: invite.encode(),
      hostConnected: true,
    );
    _resolver = WatchPartyGuestResolver(ref);
    _lockGuestPlayback();
    try {
      final SelfHostedRelayTransport transport =
          await SelfHostedRelayTransport.join(
            relay: relay,
            roomId: invite.roomId,
            joinToken: joinToken,
          );
      _bindTransport(transport);
      state = state.copyWith(participants: transport.currentParticipants);
      _onChannelOpen();
    } on Object catch (error) {
      _fail('Could not join room: $error');
    }
  }

  Future<void> _createRelayRoom(WatchPartyConnectionSettings settings) async {
    final String? rawRelay = settings.relayUrl;
    if (rawRelay == null) {
      _fail('Configure and test a self-hosted relay in Settings first.');
      return;
    }
    if (state.isActive) await leave();
    _resetSignalingState();
    final Uri relay;
    try {
      relay = WatchPartyRelayUrl.parse(rawRelay);
    } on FormatException catch (error) {
      _fail(error.message);
      return;
    }
    state = WatchPartyRoomState(
      role: WatchPartyRole.host,
      status: WatchPartyConnectionStatus.signaling,
      connectionMode: WatchPartyConnectionMode.selfHostedRelay,
      relayUrl: relay.toString(),
    );
    _resolver = WatchPartyGuestResolver(ref);
    _setCurrentPartyProgressIgnored(false);
    try {
      final SelfHostedRelayHostConnection connection =
          await SelfHostedRelayTransport.createHost(
            relay,
            pairingKey: await ref
                .read(watchPartyConnectionSettingsProvider.notifier)
                .keyFor(relay),
          );
      final WatchPartyInvite invite = WatchPartyInvite(
        roomId: connection.credentials.roomId,
        mode: WatchPartyConnectionMode.selfHostedRelay,
        relayUrl: relay,
        joinToken: connection.credentials.joinToken,
      );
      _code = connection.credentials.roomId;
      state = state.copyWith(
        roomCode: connection.credentials.roomId,
        status: WatchPartyConnectionStatus.connecting,
        inviteUrl: invite.encode(),
        participants: connection.transport.currentParticipants,
      );
      _bindTransport(connection.transport);
      _onChannelOpen();
    } on Object catch (error) {
      _fail('Could not create room: $error');
    }
  }

  void _lockGuestPlayback() {
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    playback.setGuestLocked(true);
    _setCurrentPartyProgressIgnored(false);
    playback.setGuestPermissions(
      canControlPlayback: state.permissions.canControlPlayback,
      canSeek: state.permissions.canSeek,
      canChangeSpeed: state.permissions.canChangeSpeed,
      canChangeStream: state.permissions.canChangeStream,
    );
  }

  /// Leave the party and release everything.
  Future<void> leave() async {
    await _teardown();
    state = WatchPartyRoomState.idle;
  }

  void setGuestPlaybackControlAllowed(bool allowed) {
    _updatePermissions(state.permissions.copyWith(canControlPlayback: allowed));
  }

  void setGuestSeekAllowed(bool allowed) {
    _updatePermissions(state.permissions.copyWith(canSeek: allowed));
  }

  void setGuestSpeedAllowed(bool allowed) {
    _updatePermissions(state.permissions.copyWith(canChangeSpeed: allowed));
  }

  void setGuestStreamChangeAllowed(bool allowed) {
    _updatePermissions(state.permissions.copyWith(canChangeStream: allowed));
  }

  // PlaybackSyncSink (host -> guests)

  @override
  void onHostPlay(Duration position, double speed) {
    if (state.waiting) {
      unawaited(
        ref.read(playbackControllerProvider.notifier).applyRemotePause(),
      );
      return;
    }
    _announcedPause = null;
    _sendPlayback(true, position, speed);
  }

  @override
  void onHostPause(Duration position, double speed) {
    if (state.isHost) {
      _autoResume = false;
      _announcedPause = position;
    }
    _sendPlayback(false, position, speed);
  }

  void _sendPlayback(bool playing, Duration position, double speed) {
    // Keep just the last tap until the host confirms the episode and rights.
    if (state.isGuest &&
        (state.status == WatchPartyConnectionStatus.reconnecting ||
            _awaitingSnapshot)) {
      _deferredGuestPlayback = playing;
      return;
    }
    if (!state.isConnected) return;
    final id = state.isGuest ? const Uuid().v4() : null;
    if (id != null) {
      _pendingPlayback = (id: id, sent: _clock.elapsed, playing: playing);
    }
    _send(
      WatchPartyEvent(
        type: playing ? WatchPartyEventType.play : WatchPartyEventType.pause,
        playbackRequestId: id,
        position: position,
        speed: speed,
        isPlaying: playing,
      ),
    );
  }

  @override
  void onHostSeek(Duration position, double speed, bool playing) {
    if (!state.isConnected) return;
    if (state.isHost) {
      _releaseAfterSeek = false;
      _announcedPause = null;
    }
    _send(
      WatchPartyEvent(
        type: WatchPartyEventType.seek,
        waiting: state.isHost ? state.waiting : null,
        position: position,
        speed: speed,
        isPlaying: playing,
      ),
    );
  }

  @override
  void onHostSpeed(
    double speed,
    Duration position,
    bool playing, {
    bool temporary = false,
  }) {
    if (!state.isConnected) return;
    _send(
      WatchPartyEvent(
        type: WatchPartyEventType.speed,
        position: position,
        speed: speed,
        isPlaying: playing,
        temporarySpeedActive: temporary,
      ),
    );
  }

  @override
  void onHostSourceChanged({required bool userInitiated}) {
    if (!state.isConnected &&
        !(state.isHost &&
            state.status == WatchPartyConnectionStatus.reconnecting)) {
      return;
    }
    if (state.isGuest &&
        (!userInitiated || !state.permissions.canChangeStream)) {
      return;
    }
    SourceDescriptor? descriptor = _currentDescriptor();
    if (state.isHost) {
      // A guest request is acknowledged once, after the host has finished
      // opening and aligning the new stream.
      if (_resolver?.isOpening == true && !userInitiated) return;
      final previous = _hostSource;
      _hostSource = descriptor;
      if (previous == null
          ? descriptor != null
          : !previous.sameStreamAs(descriptor)) {
        _announcedPause = null;
        _sourceRevision++;
        _waitGroup.clear();
        _buffer.reset();
        _lastReport = null;
        if (_autoResume) {
          unawaited(
            ref.read(playbackControllerProvider.notifier).applyRemotePlay(),
          );
        }
        _autoResume = false;
        state = state.copyWith(waiting: false, clearError: true);
      }
      // Keep the relay's cached selection current for late joiners.
      if (state.isConnected) _send(_snapshotEvent());
      return;
    }
    if (descriptor == null) return;
    if (state.isGuest) {
      // The host checks stream requests against its original episode ID.
      final host = _lastAppliedSource;
      if (host != null &&
          descriptor.sameEpisodeAs(
            watchPartyLocalSource(host, ref.read(legacyJsAddonsProvider)),
          )) {
        descriptor = descriptor.withAddonId(host.legacyJsAddonId);
      }
      _pendingGuestStreamRequest = descriptor;
    }
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    _send(
      WatchPartyEvent(
        type: WatchPartyEventType.streamChangeRequested,
        sourceRevision: _sourceRevision,
        position: playback.currentEnginePosition,
        speed: playback.currentPlaybackSpeed,
        isPlaying: playback.wantsPlayback,
        temporarySpeedActive: ref
            .read(playbackControllerProvider)
            .temporarySpeedActive,
        source: descriptor,
      ),
    );
  }

  void retryHostSource() {
    if (!state.isGuest || !state.isConnected || _retrying) return;
    if (_hostSource == null || _timeline == null) {
      _send(WatchPartyEvent(type: WatchPartyEventType.helloRequest));
      return;
    }
    _retrying = true;
    unawaited(
      _resolveSelection(refresh: true).whenComplete(() => _retrying = false),
    );
  }

  Future<void> selectStream(
    PartyStreamChoice? choice, {
    bool everyone = false,
  }) async {
    final source = _hostSource;
    final scope = _scope;
    if (!state.isGuest ||
        !state.isConnected ||
        source == null ||
        scope == null) {
      return;
    }
    if (choice != null && !state.streams.contains(choice)) return;
    if (everyone && (!state.permissions.canChangeStream || choice == null)) {
      return;
    }
    _personal = everyone ? null : choice;
    state = state.copyWith(
      personalStreamKey: _personal?.key,
      followHost: _personal == null,
    );
    unawaited(
      _preferences.save(scope, _personal).catchError((Object _) {
        // Private browser sessions can deny storage. Keep the in-room choice.
      }),
    );
    if (everyone) {
      final request = source.withStream(choice!);
      _pendingGuestStreamRequest = request;
      _send(
        WatchPartyEvent(
          type: WatchPartyEventType.streamChangeRequested,
          source: request,
          sourceRevision: _sourceRevision,
        ),
      );
      return;
    }
    _pendingGuestStreamRequest = null;
    await _resolveSelection();
  }

  @visibleForTesting
  void debugConnect(
    WatchPartyTransport transport,
    WatchPartyRole role, {
    WatchPartyConnectionMode mode = WatchPartyConnectionMode.selfHostedRelay,
  }) {
    state = WatchPartyRoomState(
      role: role,
      connectionMode: mode,
      status: WatchPartyConnectionStatus.connecting,
    );
    _resolver = WatchPartyGuestResolver(ref);
    if (state.isGuest) _lockGuestPlayback();
    _bindTransport(transport);
    _onChannelOpen();
  }

  // WebRTC wiring

  void _bindWebrtc(WebRtcSyncService webrtc, {required WatchPartyRole role}) {
    _bindTransport(DefaultWatchPartyTransport(webrtc, role: role));
  }

  void _bindTransport(WatchPartyTransport transport) {
    _transport = transport;
    _messageSub = transport.messages.listen(_onMessage);
    _connectionSub = transport.updates.listen(_onTransportUpdate);
    _participantsSub = transport.participants.listen((
      List<WatchPartyParticipant> participants,
    ) {
      state = state.copyWith(participants: participants);
      if (state.isHost) {
        final connected = participants
            .where((p) => p.connected)
            .map((p) => p.id)
            .toSet();
        _order.retain(connected);
        _legacySeek.removeWhere((id, _) => !connected.contains(id));
        _waitGroup.retain({
          'host',
          for (final p in participants)
            if (p.connected) p.id,
        });
        _updateWait();
      }
    });
  }

  void _onChannelOpen() {
    if (state.status == WatchPartyConnectionStatus.connected) {
      // Request a fresh snapshot after reconnecting so playback can realign.
      state = state.copyWith(status: WatchPartyConnectionStatus.connected);
      if (state.isGuest) {
        _send(WatchPartyEvent(type: WatchPartyEventType.helloRequest));
      }
      return;
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    _pairingTimeoutTimer?.cancel();
    _pairingTimeoutTimer = null;
    _signalingDone = true;
    state = state.copyWith(
      status: WatchPartyConnectionStatus.connected,
      peerConnected: true,
      clearError: true,
    );

    ref.read(playbackControllerProvider.notifier).setPlaybackSyncSink(this);
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _tick(),
    );

    if (state.isHost) {
      _hostSource = _currentDescriptor();
      _startHeartbeat();
    } else {
      _send(WatchPartyEvent(type: WatchPartyEventType.helloRequest));
    }
  }

  void _onTransportUpdate(WatchPartyTransportUpdate update) {
    if (update.status != WatchPartyConnectionStatus.connected) _drift.reset();
    if (state.status == WatchPartyConnectionStatus.error ||
        state.status == WatchPartyConnectionStatus.idle) {
      return;
    }
    if (update.status == WatchPartyConnectionStatus.error) {
      _fail(update.error ?? 'Connection lost.');
      return;
    }
    if (update.status == WatchPartyConnectionStatus.connected) {
      if (!_signalingDone) {
        _onChannelOpen();
        return;
      }
      final bool reconnecting =
          state.status == WatchPartyConnectionStatus.reconnecting;
      state = state.copyWith(
        status: WatchPartyConnectionStatus.connected,
        peerConnected: true,
        hostConnected: update.hostConnected,
        clearError: true,
      );
      if (reconnecting && state.isHost) {
        _updateWait();
        _send(_snapshotEvent());
      }
      if (reconnecting && state.isGuest) {
        _lastReport = null;
        _requestSnapshot();
      }
      return;
    }
    if (state.isGuest &&
        update.status == WatchPartyConnectionStatus.reconnecting &&
        _pendingPlayback?.playing == false) {
      // A lost pause must survive the connection. Never replay an old Play
      // over a newer room pause just because its acknowledgement was lost.
      _deferredGuestPlayback ??= false;
    }
    state = state.copyWith(
      status: update.status,
      peerConnected: update.status == WatchPartyConnectionStatus.connected,
      hostConnected: update.hostConnected,
      lastError: update.error,
    );
  }

  // Incoming messages

  void _onMessage(WatchPartyIncomingMessage incoming) {
    final WatchPartyEvent event = incoming.event;
    if (!state.isConnected) return;
    final sender = state.isHost
        ? (incoming.senderParticipantId ?? 'guest')
        : 'host';
    final snapshot = event.type == WatchPartyEventType.stateSnapshot;
    if (state.isHost &&
        event.type != WatchPartyEventType.helloRequest &&
        event.sourceRevision != null &&
        event.sourceRevision != _sourceRevision) {
      _send(
        _snapshotEvent(),
        targetParticipantId: incoming.senderParticipantId,
      );
      return;
    }
    if (state.isGuest &&
        event.sourceRevision != null &&
        event.sourceRevision! < _sourceRevision) {
      return;
    }
    if (state.isGuest &&
        !snapshot &&
        event.epoch != null &&
        (_order.gap(sender, event.sequence) ||
            (event.sourceRevision ?? 0) > _sourceRevision)) {
      if (!_awaitingSnapshot) _requestSnapshot();
      return;
    }
    if (!_order.accept(
      sender,
      event.epoch,
      event.sequence,
      refresh: snapshot && _awaitingSnapshot,
    )) {
      return;
    }
    if (event.type == WatchPartyEventType.seek && event.epoch == null) {
      final marker = (event.sentAt, event.position.inMilliseconds);
      if (_legacySeek[sender] == marker) return;
      _legacySeek[sender] = marker;
    }
    if (state.isHost) {
      if (event.type == WatchPartyEventType.helloRequest) {
        if (event.buffering case final stalled?) {
          final id =
              incoming.senderParticipantId ??
              (state.connectionMode ==
                      WatchPartyConnectionMode.defaultConnection
                  ? 'guest'
                  : null);
          if (id != null &&
              id != 'host' &&
              event.sourceRevision == _sourceRevision) {
            _waitGroup.report(id, stalled);
            _updateWait();
          }
          return;
        }
        _send(
          _snapshotEvent(),
          targetParticipantId: incoming.senderParticipantId,
        );
      } else if (event.type == WatchPartyEventType.play ||
          event.type == WatchPartyEventType.pause) {
        if (state.permissions.canControlPlayback) {
          if (state.waiting) {
            if (!event.isPlaying) _autoResume = false;
          } else {
            unawaited(_applyPlayPause(event));
          }
          // Confirm even a no-op or a command received mid-seek. All guests
          // follow this host-ordered response, including the requester.
          _sendPosition(command: event);
        }
      } else if (event.type == WatchPartyEventType.seek) {
        if (state.permissions.canSeek) {
          unawaited(_applyGuestSeek(event));
        }
      } else if (event.type == WatchPartyEventType.speed) {
        if (state.permissions.canChangeSpeed) {
          unawaited(
            ref
                .read(playbackControllerProvider.notifier)
                .applyRemoteSpeed(
                  event.speed,
                  temporary: event.temporarySpeedActive,
                ),
          );
        }
      } else if (event.type == WatchPartyEventType.streamChangeRequested) {
        unawaited(_handleGuestStreamChange(event));
      }
      return;
    }
    if (_awaitingSnapshot && !snapshot) return;
    final refresh = _awaitingSnapshot && snapshot;
    if (snapshot) _awaitingSnapshot = false;
    final revokedInFlight =
        _pendingPlayback != null &&
        event.type == WatchPartyEventType.permissionsChanged &&
        event.permissions?.canControlPlayback == false;
    if (_pendingPlayback != null &&
        (event.playbackRequestId == _pendingPlayback!.id ||
            event.waiting == true ||
            refresh ||
            event.permissions?.canControlPlayback == false ||
            (event.sourceRevision ?? _sourceRevision) != _sourceRevision)) {
      _pendingPlayback = null;
    }
    if (event.permissions != null) {
      _applyPermissions(event.permissions!);
    }
    if (revokedInFlight) {
      // Older hosts only send the permission flags. Undo the local optimistic
      // change from a fresh host position even if the relay rejected the tap.
      _requestSnapshot();
      return;
    }
    if (refresh && _deferredGuestPlayback != null) {
      final playing = _deferredGuestPlayback!;
      _deferredGuestPlayback = null;
      final sameSource =
          (event.sourceRevision ?? _sourceRevision) == _sourceRevision &&
          (_hostSource == null ||
              event.source?.sameStreamAs(_hostSource) == true);
      if (sameSource &&
          state.permissions.canControlPlayback &&
          (event.isPlaying != playing || (!playing && event.waiting == true))) {
        _sendPlayback(playing, event.position, event.speed);
      }
    }
    if (event.source != null) {
      final revision = event.sourceRevision;
      if (revision != null) {
        if (!_supportsWaiting || _sourceRevision != revision) {
          _lastReport = null;
          _buffer.reset();
        }
        _supportsWaiting = true;
        _sourceRevision = revision;
      }
    }
    final waitChanged = event.waiting != null && state.waiting != event.waiting;
    if (waitChanged) state = state.copyWith(waiting: event.waiting);
    if (event.type != WatchPartyEventType.permissionsChanged &&
        event.type != WatchPartyEventType.helloRequest &&
        event.type != WatchPartyEventType.streamChangeRequested) {
      if (event.type != WatchPartyEventType.positionSync ||
          !event.isPlaying ||
          state.waiting ||
          event.speed != _timeline?.speed) {
        _drift.reset();
      }
      if (event.type == WatchPartyEventType.positionSync &&
          event.isPlaying &&
          !state.waiting) {
        final previous = _progress.hasSample;
        final valid = _progress.observe(
          event.sentAt,
          event.position,
          event.speed,
        );
        // A discontinuity can start a drift candidate but cannot confirm it.
        _consistent = valid;
        _confirmedMovement = previous && valid;
        _moving = event.advancing != false;
        if (!valid || !_moving) _drift.reset();
      } else {
        _progress.reset();
        _confirmedMovement = false;
        _consistent = true;
        _moving = event.advancing != false;
      }
      // The host sends a pause directly, or acknowledges a guest tap with
      // a positionSync. A regular paused heartbeat must not cause more seeks.
      if (event.isPlaying ||
          state.waiting ||
          event.type == WatchPartyEventType.seek ||
          event.source != null) {
        _alignOnPause = false;
      } else if (_pendingPlayback == null &&
          (event.type == WatchPartyEventType.pause ||
              (event.type == WatchPartyEventType.positionSync &&
                  (event.playbackRequestId != null ||
                      waitChanged ||
                      _timeline?.isPlaying == true)))) {
        _alignOnPause = true;
      }
      _timeline = event;
      _receivedAt = _clock.elapsed;
      _anchor = _expectedPosition(event);
      _resolver?.updateTarget(
        _anchor,
        event.speed,
        event.temporarySpeedActive,
        !state.waiting &&
            (_pendingPlayback == null
                ? event.isPlaying
                : ref.read(playbackControllerProvider).desiredPlaying),
      );
    }
    // Guest side: apply the host's global state.
    switch (event.type) {
      case WatchPartyEventType.play:
        unawaited(_applyPlayPause(event));
      case WatchPartyEventType.pause:
        unawaited(_applyPlayPause(event));
      case WatchPartyEventType.seek:
        unawaited(_applySeek(event));
      case WatchPartyEventType.speed:
        unawaited(
          ref
              .read(playbackControllerProvider.notifier)
              .applyRemoteSpeed(
                event.speed,
                temporary: event.temporarySpeedActive,
              ),
        );
      case WatchPartyEventType.positionSync:
        unawaited(_applyPositionSync(event, waitChanged: waitChanged));
      case WatchPartyEventType.sourceChanged:
      case WatchPartyEventType.episodeChanged:
      case WatchPartyEventType.stateSnapshot:
        if (refresh && event.source == null && _hostSource == null) {
          unawaited(_applyPositionSync(event, waitChanged: waitChanged));
          break;
        }
        if (refresh &&
            event.source != null &&
            event.source!.sameEpisodeAs(_hostSource) &&
            event.source!.sameStreamAs(_hostSource) &&
            !_loadingSource &&
            !_sourceFailed &&
            (ref
                            .read(playbackControllerProvider.notifier)
                            .currentEnginePosition -
                        _anchor)
                    .abs() >
                const Duration(milliseconds: 350) &&
            (event.advancing != false ||
                !event.isPlaying ||
                _pendingPlayback?.playing == false)) {
          unawaited(_applySeek(event));
        }
        unawaited(_applySource(event));
      case WatchPartyEventType.streamChangeRequested:
      case WatchPartyEventType.helloRequest:
      case WatchPartyEventType.permissionsChanged:
        break;
    }
  }

  void _updatePermissions(WatchPartyPermissions permissions) {
    if (!state.isHost) return;
    final revoked =
        state.permissions.canControlPlayback && !permissions.canControlPlayback;
    state = state.copyWith(permissions: permissions);
    _sendPermissions();
    if (revoked) _sendPosition();
  }

  void _sendPermissions({String? targetParticipantId}) {
    if (!state.isConnected) return;
    _send(
      WatchPartyEvent(
        type: WatchPartyEventType.permissionsChanged,
        permissions: state.permissions,
      ),
      targetParticipantId: targetParticipantId,
    );
  }

  void _applyPermissions(WatchPartyPermissions permissions) {
    state = state.copyWith(permissions: permissions);
    ref
        .read(playbackControllerProvider.notifier)
        .setGuestPermissions(
          canControlPlayback: permissions.canControlPlayback,
          canSeek: permissions.canSeek,
          canChangeSpeed: permissions.canChangeSpeed,
          canChangeStream: permissions.canChangeStream,
        );
  }

  Future<void> _handleGuestStreamChange(WatchPartyEvent event) async {
    final SourceDescriptor? requested = event.source;
    final SourceDescriptor? current = _currentDescriptor();
    if (!state.permissions.canChangeStream ||
        (event.sourceRevision != null &&
            event.sourceRevision != _sourceRevision) ||
        requested == null ||
        !requested.sameEpisodeAs(_hostSource) ||
        !requested.sameEpisodeAs(current)) {
      // Reassert the authoritative host selection so a request made just as
      // permission was revoked cannot leave the guest on a private fork.
      _send(_snapshotEvent());
      return;
    }

    final WatchPartyGuestResolver? resolver = _resolver;
    if (resolver == null) {
      _send(_snapshotEvent());
      return;
    }
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    final Duration position = playback.currentEnginePosition;
    final double speed = playback.currentPlaybackSpeed;
    final bool playing = playback.wantsPlayback;
    final bool temporarySpeedActive = ref
        .read(playbackControllerProvider)
        .temporarySpeedActive;
    final bool alreadySelected = requested.sameStreamAs(current);
    try {
      final bool applied = await resolver.apply(
        requested,
        position: position,
        speed: speed,
        temporarySpeedActive: temporarySpeedActive,
        playing: playing,
        syncQuality: false,
        forceReload: !alreadySelected,
      );
      if (!applied || !ref.mounted || resolver != _resolver) return;
      onHostSourceChanged(userInitiated: false);
    } on Object {
      if (!ref.mounted || resolver != _resolver) return;
      state = state.copyWith(lastError: watchPartyPlaybackFailedError);
      _send(_snapshotEvent());
    }
  }

  Future<void> _applyPlayPause(WatchPartyEvent event) async {
    final playback = ref.read(playbackControllerProvider.notifier);
    // A heartbeat or an earlier acknowledgement can cross a guest tap.
    // Only the host's response to the latest tap can supersede it.
    if (state.isGuest && _pendingPlayback != null && !state.waiting) return;
    if (state.isGuest && (_loadingSource || _sourceFailed) && event.isPlaying) {
      return;
    }
    if (event.isPlaying && !state.waiting) {
      await playback.applyRemotePlay();
    } else {
      await playback.applyRemotePause();
      if (ref.mounted && _timeline == event) _alignPausedGuest();
    }
  }

  // Wait for this decoder to pause, including a pending seek or buffer.
  // Only guests align. A guest with pause permission cannot seek the host.
  void _alignPausedGuest() {
    if (!_alignOnPause ||
        !state.isGuest ||
        !state.isConnected ||
        _awaitingSnapshot ||
        _pendingPlayback != null ||
        _loadingSource ||
        _sourceFailed ||
        state.waiting) {
      return;
    }
    final playback = ref.read(playbackControllerProvider.notifier);
    final status = ref.read(playbackControllerProvider);
    final engine = status.engine?.state.value;
    if (playback.wantsPlayback ||
        playback.partySeeking ||
        status.playPauseOperationInFlight ||
        status.loading ||
        engine == null ||
        !engine.isInitialized ||
        engine.isBuffering ||
        engine.isPlaying) {
      return;
    }
    _alignOnPause = false;
    if (engine.position.inMilliseconds == _anchor.inMilliseconds) return;
    _lastCorrection = _clock.elapsed;
    _note('pauseAlignment', _anchor, sequence: _timeline?.sequence);
    unawaited(playback.applyRemoteSeek(_anchor));
  }

  Future<void> _applySeek(WatchPartyEvent event) async {
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    if (_loadingSource) return;
    _lastCorrection = _clock.elapsed;
    final generation = ++_seekGeneration;
    _note(event.type.name, _expectedPosition(event), sequence: event.sequence);
    await playback.applyRemoteSeek(_expectedPosition(event));
    if (!ref.mounted ||
        generation != _seekGeneration ||
        !state.isGuest ||
        !state.isConnected) {
      return;
    }
    if (!playback.lastPartySeekConfirmed) {
      _requestSnapshot();
      return;
    }
    if (_timeline != event) return;
    await _applyPlayPause(event);
  }

  Future<void> _applyGuestSeek(WatchPartyEvent event) async {
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    final generation = ++_seekGeneration;
    final revision = _sourceRevision;
    _note('guestRequest', _expectedPosition(event), sequence: event.sequence);
    await playback.applyRemoteSeek(_expectedPosition(event));
    if (!ref.mounted ||
        generation != _seekGeneration ||
        !state.isConnected ||
        !state.isHost ||
        revision != _sourceRevision) {
      return;
    }
    if (!playback.lastPartySeekConfirmed || !state.permissions.canSeek) {
      _send(_snapshotEvent());
      return;
    }
    // A seek changes the position only. Its original play flag may predate
    // a newer pause (or resume) from any participant.
    onHostSeek(
      ref.read(playbackControllerProvider).engine?.state.value.position ??
          playback.currentEnginePosition,
      playback.currentPlaybackSpeed,
      !state.waiting && playback.wantsPlayback,
    );
  }

  Duration get _targetPosition {
    final event = _timeline;
    final age = _clock.elapsed - _receivedAt;
    if (event == null ||
        !event.isPlaying ||
        state.waiting ||
        !_moving ||
        age > PartyDriftMonitor.maxAnchorAge) {
      return _anchor;
    }
    return _anchor + age * event.speed;
  }

  Future<void> _applyPositionSync(
    WatchPartyEvent event, {
    bool waitChanged = false,
  }) async {
    final playback = ref.read(playbackControllerProvider.notifier);
    // Pause before awaiting a speed change or source resolution. A slow
    // settings write must not keep one participant playing.
    if ((!event.isPlaying || state.waiting) &&
        (playback.wantsPlayback || playback.needsGuestTap)) {
      await _applyPlayPause(event);
      if (!ref.mounted || _timeline != event) return;
    }
    if (_loadingSource || _sourceFailed) return;
    // A guest who tapped Pause may already have paused optimistically.
    _alignPausedGuest();
    final localTemporary = ref
        .read(playbackControllerProvider)
        .temporarySpeedActive;
    if ((playback.currentPlaybackSpeed - event.speed).abs() > 0.01 ||
        localTemporary != event.temporarySpeedActive) {
      await playback.applyRemoteSpeed(
        event.speed,
        temporary: event.temporarySpeedActive,
      );
    }
    if (!ref.mounted || _timeline != event) return;
    // During stall detection one player can advance several seconds past
    // another. Align once while paused, or on release for a recovering guest.
    // Ordinary heartbeats must never turn into repeated seeks.
    // A host can release a silent stall before our next readiness report.
    // Align to that explicit release before starting the recovered player.
    if (waitChanged &&
        (!state.waiting || !_buffer.stalled) &&
        !playback.partySeeking) {
      final engine = ref.read(playbackControllerProvider).engine?.state.value;
      if (engine != null && engine.isInitialized && !engine.isBuffering) {
        final delta = (_anchor - engine.position).abs();
        if (delta >= const Duration(milliseconds: 1500)) {
          if (delta > const Duration(seconds: 8)) {
            _requestSnapshot();
            return;
          }
          _note('waitAlignment', _anchor, sequence: event.sequence);
          _lastCorrection = _clock.elapsed;
          await playback.applyRemoteSeek(_anchor);
          if (!ref.mounted || _timeline != event) return;
          if (!playback.lastPartySeekConfirmed) {
            _requestSnapshot();
            return;
          }
        }
      }
    }
    if (event.isPlaying &&
        !state.waiting &&
        !playback.wantsPlayback &&
        !playback.needsGuestTap) {
      await _applyPlayPause(event);
    }
  }

  void _tick() {
    if (!state.isConnected) return;
    final status = ref.read(playbackControllerProvider);
    final playback = ref.read(playbackControllerProvider.notifier);
    final engine = status.engine?.state.value;
    final now = _clock.elapsed;
    final pending =
        _loadingSource ||
        _sourceFailed ||
        status.loading ||
        status.error != null;
    final probe = switch (status.engine) {
      final PausedBufferProbe value => value,
      _ => null,
    };
    final playing = playback.wantsPlayback;
    final seeking = playback.partySeeking;
    if (_releaseAfterSeek && !seeking) _sendPosition();
    final stalled = _buffer.sample(
      now,
      engine,
      pending: pending,
      playing: playing,
      seeking: seeking,
      pausedReadiness: _buffer.stalled && !pending && !playing && !seeking
          ? probe?.pausedReadiness
          : null,
    );
    if (stalled != _lastReport) {
      _lastReport = stalled;
      if (state.isHost) {
        _waitGroup.report('host', stalled);
        _updateWait();
      } else if (_supportsWaiting) {
        _send(
          WatchPartyEvent(
            type: WatchPartyEventType.helloRequest,
            buffering: stalled,
            sourceRevision: _sourceRevision,
          ),
        );
      }
    }
    if (_buffer.needsProbe && !_probing && !pending && probe != null) {
      _probing = true;
      unawaited(
        probe.refreshBufferedRanges().whenComplete(() => _probing = false),
      );
    }
    // Resolution can take several seconds while the previous engine is
    // still visible. Pause that engine too, even before the new URL arrives.
    if (state.waiting && !status.loading && playback.wantsPlayback) {
      unawaited(playback.applyRemotePause());
    }
    // A decoder can start late after a seek or a buffered play. Give the
    // pause callback time to arrive, then correct only that decoder.
    if (!playback.wantsPlayback &&
        engine?.isPlaying == true &&
        !status.playPauseOperationInFlight &&
        !status.loading &&
        !seeking) {
      _pauseMismatchSince ??= now;
      if (now - _pauseMismatchSince! >= const Duration(milliseconds: 500)) {
        _pauseMismatchSince = null;
        unawaited(playback.applyRemotePause());
      }
    } else {
      _pauseMismatchSince = null;
    }
    if (state.isHost) {
      // Pause is announced at tap time. A slow decoder can advance before
      // stopping. Only send a second pause if the final position differs.
      final announced = _announcedPause;
      if (announced != null &&
          !pending &&
          !seeking &&
          !status.playPauseOperationInFlight &&
          engine != null &&
          engine.isInitialized &&
          !engine.isBuffering &&
          !engine.isPlaying) {
        _announcedPause = null;
        if (!playback.wantsPlayback &&
            !state.waiting &&
            engine.position.inMilliseconds != announced.inMilliseconds) {
          _sendPlayback(false, engine.position, playback.currentPlaybackSpeed);
        }
      }
      return;
    }
    final event = _timeline;
    if (!state.isGuest) return;
    if (_awaitingSnapshot &&
        _lastRefresh != null &&
        now - _lastRefresh! > const Duration(seconds: 10)) {
      _requestSnapshot();
    }
    // Earlier hosts do not echo IDs. Fall back to a fresh authoritative
    // snapshot if the acknowledgement is missing, without replaying the tap.
    if (_pendingPlayback != null) {
      if (now - _pendingPlayback!.sent >= const Duration(seconds: 3)) {
        _requestSnapshot();
      }
      return;
    }
    if (event == null) return;
    if (_alignOnPause) _alignPausedGuest();
    if (pending ||
        !_moving ||
        _awaitingSnapshot ||
        stalled ||
        state.waiting ||
        engine == null ||
        !engine.isInitialized ||
        !engine.isPlaying ||
        engine.isBuffering ||
        playback.partySeeking ||
        status.temporarySpeedActive ||
        !playback.wantsPlayback ||
        !event.isPlaying ||
        now - _receivedAt > PartyDriftMonitor.maxAnchorAge) {
      _drift.reset();
      return;
    }
    if (_correcting) return;
    final distance = (_targetPosition - playback.currentEnginePosition).abs();
    if (distance > const Duration(seconds: 8)) {
      if (!_confirmedMovement ||
          event.type != WatchPartyEventType.positionSync) {
        return;
      }
      if (_lastRefresh == null ||
          now - _lastRefresh! > PartyDriftMonitor.maxAnchorAge) {
        _requestSnapshot();
      }
      return;
    }
    final correction = _drift.sample(
      _targetPosition - playback.currentEnginePosition,
      now: now,
      sentAt: event.sentAt,
    );
    if (!_consistent || correction != PartyCorrection.seek) return;
    if (_lastCorrection != null &&
        now - _lastCorrection! < const Duration(seconds: 3)) {
      return;
    }
    _lastCorrection = now;
    _correcting = true;
    _note('drift', _targetPosition, sequence: event.sequence);
    unawaited(
      playback
          .applyRemoteSeek(_targetPosition)
          .whenComplete(() => _correcting = false),
    );
  }

  void continueWithoutWaiting() {
    if (!state.isHost || !state.waiting) return;
    _waitGroup.bypass();
    _updateWait();
  }

  void _updateWait() {
    if (!state.isHost ||
        !state.isConnected ||
        _waitGroup.waiting == state.waiting) {
      return;
    }
    final playback = ref.read(playbackControllerProvider.notifier);
    final waiting = _waitGroup.waiting;
    _note(waiting ? 'wait' : 'ready', playback.currentEnginePosition);
    state = state.copyWith(waiting: waiting);
    if (waiting) {
      _autoResume = playback.wantsPlayback;
      unawaited(playback.applyRemotePause());
    } else if (_autoResume) {
      _autoResume = false;
      unawaited(playback.applyRemotePlay());
    }
    // The seek event carries the wait flag. If a seek is cancelled or fails
    // there may be no such event, so flush the release on the next safe tick.
    _releaseAfterSeek = !waiting && playback.partySeeking;
    if (!_releaseAfterSeek) _sendPosition();
  }

  void _sendPosition({WatchPartyEvent? command}) {
    if (!state.isHost || !state.isConnected) return;
    final playback = ref.read(playbackControllerProvider.notifier);
    _releaseAfterSeek = false;
    final position =
        ref.read(playbackControllerProvider).engine?.state.value.position ??
        playback.currentEnginePosition;
    if (command != null) {
      _announcedPause = command.isPlaying ? null : position;
    }
    _send(
      WatchPartyEvent(
        type: WatchPartyEventType.positionSync,
        playbackRequestId: command?.playbackRequestId,
        advancing: _buffer.advancing(_clock.elapsed) && !playback.partySeeking,
        position: position,
        speed: playback.currentPlaybackSpeed,
        isPlaying: !state.waiting && playback.wantsPlayback,
        sourceRevision: _sourceRevision,
        waiting: state.waiting,
        temporarySpeedActive: ref
            .read(playbackControllerProvider)
            .temporarySpeedActive,
      ),
    );
  }

  Future<void> _applySource(WatchPartyEvent event) async {
    final source = event.source;
    if (source == null || _resolver == null) return;
    final previous = _hostSource;
    _hostSource = source;
    final scope = _preferences.scope(source);
    if (_scope != scope) {
      final token = ++_request;
      _loadingSource = true;
      _resolver?.cancel();
      state = state.copyWith(
        streams: const [],
        clearError: true,
        followHost: true,
      );
      PartyStreamChoice? choice;
      try {
        choice = await _preferences.read(scope);
      } catch (_) {
        // A browser may restrict persistent storage. The room still works.
      }
      if (!ref.mounted || token != _request) return;
      _scope = scope;
      _personal = choice;
      state = state.copyWith(
        personalStreamKey: choice?.key,
        followHost: choice == null,
      );
    } else if (_pendingGuestStreamRequest == null &&
        source.sameEpisodeAs(previous) &&
        (_personal != null || source.sameStreamAs(previous))) {
      // Repeated snapshots update time, never cancel a local choice or retry
      // a failed source unprompted.
      if (!_loadingSource && !_sourceFailed) await _applyPositionSync(event);
      return;
    }
    final policy = watchPartySourceApplyPolicy(
      connectionMode: state.connectionMode,
      descriptor: _personal == null ? source : source.withStream(_personal!),
      lastAppliedSource: _lastAppliedSource,
      eventType: event.type,
      hasPendingGuestStreamRequest: _pendingGuestStreamRequest != null,
    );
    _pendingGuestStreamRequest = null;
    if (policy.shouldApply) {
      await _resolveSelection(refresh: policy.forceReload);
    }
  }

  Future<void> _resolveSelection({bool refresh = false}) async {
    final resolver = _resolver;
    final host = _hostSource;
    final timeline = _timeline;
    if (resolver == null || host == null || timeline == null) return;
    final descriptor = _personal == null ? host : host.withStream(_personal!);
    if (!refresh &&
        resolver.isOpening &&
        descriptor.sameStreamAs(resolver.openingSource)) {
      return;
    }
    final token = ++_request;
    _loadingSource = true;
    _sourceFailed = false;
    _drift.reset();
    _lastCorrection = null;
    final sameEpisode = descriptor.sameEpisodeAs(_lastAppliedSource);
    state = state.copyWith(
      clearError: true,
      streams: sameEpisode ? state.streams : const [],
    );
    try {
      final applied = await resolver.apply(
        descriptor,
        position: _targetPosition,
        speed: timeline.speed,
        temporarySpeedActive: timeline.temporarySpeedActive,
        playing: timeline.isPlaying && !state.waiting,
        syncQuality: _lastAppliedSource == null,
        forceReload: refresh,
      );
      if (!applied || !ref.mounted || token != _request) return;
      _loadingSource = false;
      _lastAppliedSource = descriptor;
      state = state.copyWith(
        clearError: true,
        streams: resolver.choices.isEmpty && sameEpisode
            ? state.streams
            : resolver.choices,
      );
      final latest = _timeline;
      if (latest != null && latest != timeline) {
        await _applyPositionSync(latest);
      }
    } on Object catch (error) {
      if (!ref.mounted || token != _request || !state.isConnected) return;
      _sourceFailed = true;
      // A missing dub can fail before a replacement engine is created.
      // Stop the previous episode instead of playing it behind the error.
      unawaited(
        ref.read(playbackControllerProvider.notifier).applyRemotePause(),
      );
      state = state.copyWith(
        streams: resolver.choices.isEmpty && sameEpisode
            ? state.streams
            : resolver.choices,
        directPlayback: error is WatchPartySourceUnavailable
            ? error.directPlayback
            : null,
        lastError: error is WatchPartySourceUnavailable
            ? error.message
            : watchPartyPlaybackFailedError,
      );
    } finally {
      if (token == _request) _loadingSource = false;
    }
  }

  /// expected = position + ((now - sentAt) / 1000) * speed, when playing.
  Duration _expectedPosition(WatchPartyEvent event) {
    return event.expectedPositionAt(DateTime.now().millisecondsSinceEpoch);
  }

  void _setCurrentPartyProgressIgnored(bool ignored) {
    if (_currentDescriptor() == null) return;
    ref
        .read(playbackControllerProvider.notifier)
        .setCurrentItemProgressIgnored(ignored);
  }

  // Host snapshot / heartbeat

  WatchPartyEvent _snapshotEvent() {
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    return WatchPartyEvent(
      type: WatchPartyEventType.stateSnapshot,
      advancing: _buffer.advancing(_clock.elapsed) && !playback.partySeeking,
      sourceRevision: _sourceRevision,
      waiting: state.waiting,
      position:
          ref.read(playbackControllerProvider).engine?.state.value.position ??
          playback.currentEnginePosition,
      speed: playback.currentPlaybackSpeed,
      isPlaying: !state.waiting && playback.wantsPlayback,
      temporarySpeedActive: ref
          .read(playbackControllerProvider)
          .temporarySpeedActive,
      // A personal mirror may share a stream key with the room’s source.
      source: _hostSource,
      permissions: state.permissions,
    );
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    final Duration interval =
        state.connectionMode == WatchPartyConnectionMode.selfHostedRelay
        ? const Duration(seconds: 10)
        : _heartbeat;
    _heartbeatTimer = Timer.periodic(interval, (_) {
      if (!state.isHost || !state.isConnected) return;
      if (ref.read(playbackControllerProvider).engine == null ||
          ref.read(playbackControllerProvider.notifier).partySeeking) {
        return;
      }
      _sendPosition();
    });
  }

  SourceDescriptor? _currentDescriptor() {
    return watchPartySourceDescriptorFor(
      ref.read(playbackControllerProvider),
      addons: ref.read(legacyJsAddonsProvider),
    );
  }

  // Signaling polling

  void _startHostPolling() {
    _pollTimer?.cancel();
    _startPairingDeadline(
      'Nobody joined within 60 seconds. Create a new room to try again.',
      deleteRoom: true,
    );
    _scheduleHostPoll();
  }

  void _scheduleHostPoll() {
    _pollTimer?.cancel();
    if (_signalingDone || !state.isActive) return;
    _pollTimer = Timer(_nextSignalingPoll, () async {
      await _pollHostOnce();
      _scheduleNextPoll(_scheduleHostPoll);
    });
  }

  void _scheduleNextPoll(VoidCallback schedule) {
    if (_signalingDone ||
        !state.isActive ||
        _remoteAnswerSet ||
        state.status == WatchPartyConnectionStatus.error ||
        state.status == WatchPartyConnectionStatus.closed) {
      return;
    }
    _nextSignalingPoll = _nextSignalingPoll * 2;
    if (_nextSignalingPoll > _maxSignalingPoll) {
      _nextSignalingPoll = _maxSignalingPoll;
    }
    schedule();
  }

  Future<void> _pollHostOnce() async {
    final String? code = _code;
    if (_signalingDone ||
        code == null ||
        _remoteAnswerSet ||
        _hostAnswerFetches >= _maxHostAnswerFetches) {
      return;
    }
    final SignalingService? signaling = _signaling;
    final WebRtcSyncService? webrtc = _webrtc;
    if (signaling == null || webrtc == null) return;
    try {
      _hostAnswerFetches++;
      final Map<String, dynamic>? answer = await signaling.fetchAnswer(
        code,
        wait: true,
      );
      if (answer == null) {
        if (_hostAnswerFetches >= _maxHostAnswerFetches) {
          _fail(
            'Nobody joined within 60 seconds. Create a new room to try again.',
            deleteRoom: false,
          );
        }
        return;
      }
      _remoteAnswerSet = true;
      await webrtc.setRemoteAnswer(answer);
      _pollTimer?.cancel();
      _pollTimer = null;
      _nextSignalingPoll = _initialSignalingPoll;
      state = state.copyWith(status: WatchPartyConnectionStatus.connecting);
    } on Object catch (error) {
      debugPrint('[WatchParty] host poll error: $error');
    }
  }

  void _startPairingDeadline(String message, {required bool deleteRoom}) {
    _pairingTimeoutTimer?.cancel();
    _pairingTimeoutTimer = Timer(_pairingTimeout, () {
      if (_signalingDone || state.isConnected) return;
      _fail(message, deleteRoom: deleteRoom);
    });
  }

  // Teardown

  void _send(WatchPartyEvent event, {String? targetParticipantId}) {
    final sequence = targetParticipantId == null ? ++_sequence : _sequence;
    unawaited(
      _transport?.send(
        event.ordered(_epoch, sequence, _sourceRevision),
        targetParticipantId: targetParticipantId,
      ),
    );
  }

  void _fail(String message, {bool deleteRoom = false}) {
    _syncTimer?.cancel();
    _syncTimer = null;
    _request++;
    _resolver?.cancel();
    _pollTimer?.cancel();
    _pollTimer = null;
    _pairingTimeoutTimer?.cancel();
    _pairingTimeoutTimer = null;
    _finalizeTimer?.cancel();
    _finalizeTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _signalingDone = true;

    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    playback.setPlaybackSyncSink(null);
    playback.setGuestLocked(false);
    if (state.isGuest) _setCurrentPartyProgressIgnored(false);

    final String? code = _code;
    // Rooms have a short KV TTL. Avoid delete calls in failure paths so a bad
    // pairing attempt stays bounded to a tiny number of Worker requests.
    if (deleteRoom && code != null) {
      debugPrint('[WatchParty] room $code will expire automatically.');
    }
    unawaited(_disposePeerAfterFailure());

    state = state.copyWith(
      status: WatchPartyConnectionStatus.error,
      peerConnected: false,
      lastError: message,
    );
  }

  void _resetSignalingState() {
    _code = null;
    _order.clear();
    _legacySeek.clear();
    _progress.reset();
    _epoch = const Uuid().v4();
    _sequence = 0;
    _seekGeneration++;
    _lastRefresh = null;
    _moving = true;
    _consistent = true;
    _confirmedMovement = false;
    _awaitingSnapshot = false;
    _pendingPlayback = null;
    _deferredGuestPlayback = null;
    _releaseAfterSeek = false;
    _pauseMismatchSince = null;
    _nextSignalingPoll = _initialSignalingPoll;
    _hostAnswerFetches = 0;
    _remoteAnswerSet = false;
    _signalingDone = false;
    _lastAppliedSource = null;
    _pendingGuestStreamRequest = null;
    _request++;
    _lastCorrection = null;
    _hostSource = null;
    _timeline = null;
    _alignOnPause = false;
    _announcedPause = null;
    _scope = null;
    _personal = null;
    _supportsWaiting = false;
    _sourceRevision = 0;
    _autoResume = _sourceFailed = _loadingSource = _retrying = false;
    _lastReport = null;
    _waitGroup.clear();
    _buffer.reset();
    _drift.reset();
  }

  Future<void> _disposePeerAfterFailure() async {
    final StreamSubscription<WatchPartyIncomingMessage>? messageSub =
        _messageSub;
    final StreamSubscription<WatchPartyTransportUpdate>? connectionSub =
        _connectionSub;
    final StreamSubscription<List<WatchPartyParticipant>>? participantsSub =
        _participantsSub;
    final WatchPartyTransport? transport = _transport;

    _messageSub = null;
    _connectionSub = null;
    _participantsSub = null;
    _transport = null;
    _webrtc = null;
    _resolver = null;

    await messageSub?.cancel();
    await connectionSub?.cancel();
    await participantsSub?.cancel();
    await transport?.disconnect();
  }

  Future<void> _teardown() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _request++;
    _resolver?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _pollTimer = null;
    _pairingTimeoutTimer?.cancel();
    _pairingTimeoutTimer = null;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _finalizeTimer?.cancel();
    _finalizeTimer = null;
    await _messageSub?.cancel();
    await _connectionSub?.cancel();
    await _participantsSub?.cancel();
    _messageSub = null;
    _connectionSub = null;
    _participantsSub = null;

    if (!ref.mounted) {
      await _transport?.disconnect();
      return;
    }
    // Release playback hooks.
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    playback.setPlaybackSyncSink(null);
    playback.setGuestLocked(false);
    if (state.isGuest) _setCurrentPartyProgressIgnored(false);

    // Let the room expire by TTL; no cleanup request is needed.
    await _transport?.disconnect(closeRoom: state.isHost);
    _transport = null;
    _webrtc = null;
    _signaling = null;
    _resolver = null;
    _resetSignalingState();
  }
}
