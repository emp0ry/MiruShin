import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/router.dart';
import '../../../core/platform/legacy_js_names.dart';
import '../../../shared/models/media_item.dart';
import '../../addons/application/legacy_addon_access.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/application/legacy_js_source_providers.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../downloads/application/downloads_provider.dart';
import '../../downloads/application/offline_playback.dart';
import '../../downloads/data/download_store.dart';
import '../../downloads/domain/download_identity.dart';
import '../../downloads/domain/download_models.dart';
import '../../player/application/playback_controller.dart';
import '../../player/application/player_host.dart';
import '../../player/domain/player_models.dart';
import '../../player/presentation/player_host_layer.dart';
import '../../watch/domain/normalized_models.dart';
import '../../watch/domain/stream_identity.dart';
import '../domain/watch_party_models.dart';
import 'watch_party_download_matcher.dart';
import 'watch_party_source_descriptor.dart';

const String watchPartyMissingAddonError =
    'Install the same module as the host, then retry.';
const String watchPartyDisabledAddonError =
    'The host’s module is installed. Review and enable it in Addons, then retry.';
const String watchPartySourceUnavailableError =
    "The host's selected stream is not available on this device.";
const String watchPartyPlaybackFailedError =
    "Could not play the host's source on this device.";

class WatchPartySourceUnavailable implements Exception {
  const WatchPartySourceUnavailable(this.message, {this.directPlayback});

  final String message;
  final WatchPartyDirectPlaybackOffer? directPlayback;

  @override
  String toString() => message;
}

enum WatchPartyResolutionTarget { local, online, missingAddon }

WatchPartyResolutionTarget watchPartyResolutionTarget({
  required bool hasPlayableDownload,
  required bool addonInstalled,
}) {
  if (hasPlayableDownload) return WatchPartyResolutionTarget.local;
  return addonInstalled
      ? WatchPartyResolutionTarget.online
      : WatchPartyResolutionTarget.missingAddon;
}

class WatchPartyResolutionGuard {
  int _generation = 0;

  int begin() => ++_generation;

  bool isCurrent(int generation) => generation == _generation;
}

typedef _GuestPlaybackTarget = ({
  SourceDescriptor source,
  Duration position,
  double speed,
  bool temporarySpeedActive,
  bool playing,
});

/// Resolves the host's canonical source on this device. A compatible completed
/// download wins regardless of whether the host itself is online or offline;
/// otherwise the same addon re-resolves an online URL locally.
class WatchPartyGuestResolver {
  WatchPartyGuestResolver(this._ref);

  final Ref _ref;
  final WatchPartyResolutionGuard _guard = WatchPartyResolutionGuard();

  _GuestPlaybackTarget? _opening;
  SourceDescriptor? get openingSource => _opening?.source;
  bool get isOpening => _opening != null;

  List<PartyStreamChoice> choices = const [];

  void cancel() {
    _guard.begin();
    _opening = null;
    choices = const [];
  }

  void updateTarget(
    Duration position,
    double speed,
    bool temporary,
    bool playing,
  ) {
    final active = _opening;
    if (active == null) return;
    _opening = (
      source: active.source,
      position: position,
      speed: speed,
      temporarySpeedActive: temporary,
      playing: playing,
    );
  }

  Future<bool> apply(
    SourceDescriptor source, {
    required Duration position,
    required double speed,
    required bool temporarySpeedActive,
    required bool playing,
    bool syncQuality = true,
    bool forceReload = false,
  }) async {
    // The relay can resend a snapshot on tab focus or reconnect while the
    // player route is still mounting. Keep the latest target without pushing
    // another page or restarting the same decoder.
    final duplicate = !forceReload && source.sameStreamAs(_opening?.source);
    _opening = (
      source: source,
      position: position,
      speed: speed,
      temporarySpeedActive: temporarySpeedActive,
      playing: playing,
    );
    if (duplicate) return false;

    final generation = _guard.begin();
    choices = const [];
    try {
      final ready = await _prepare(
        source,
        generation: generation,
        position: position,
        syncQuality: syncQuality,
        forceReload: forceReload,
      );
      if (!ready || !_isCurrent(generation)) return false;
      return await _align(generation);
    } finally {
      if (_isCurrent(generation)) _opening = null;
    }
  }

  Future<bool> _prepare(
    SourceDescriptor source, {
    required int generation,
    required Duration position,
    required bool syncQuality,
    required bool forceReload,
  }) async {
    // An invite can arrive before IndexedDB has restored the addon registry.
    final addons = _ref.read(legacyJsAddonsProvider.notifier);
    final DownloadController downloads = _ref.read(downloadsProvider.notifier);
    await Future.wait([addons.ensureLoaded(), downloads.ensureLoaded()]);
    if (!_isCurrent(generation)) return false;
    final descriptor = watchPartyLocalSource(
      source,
      _ref.read(legacyJsAddonsProvider),
    );
    final PlaybackController playback = _ref.read(
      playbackControllerProvider.notifier,
    );

    final MediaPlaybackItem? current = _ref
        .read(playbackControllerProvider)
        .item;
    if (current != null && _isSameEpisode(current, descriptor)) {
      playback.setCurrentItemProgressIgnored(false);
    }

    final String? rootPath = downloads.rootPath;
    final List<DownloadedEpisode> snapshot = _ref.read(downloadsProvider);
    final DownloadStore store = _ref.read(downloadStoreProvider);
    final WatchPartyDownloadMatch? localMatch = rootPath == null
        ? null
        : selectWatchPartyDownload(
            descriptor: descriptor,
            downloads: snapshot,
            isPlayable: (DownloadedEpisode episode) =>
                store.hasPlayableFile(rootPath, episode),
          );
    final currentState = _ref.read(playbackControllerProvider);
    final bool sameCurrentSource = _isSameSource(currentState, descriptor);
    final bool currentSourceIsOffline = currentState.server?.id == 'offline';

    // A matching local download must be considered before reusing an already
    // initialized online source. Otherwise a guest who had the same episode
    // open online would never switch to the downloaded copy when joining or
    // receiving a fresh party snapshot.
    if (!forceReload &&
        shouldReuseCurrentWatchPartySource(
          sameCurrentSource: sameCurrentSource,
          currentSourceIsOffline: currentSourceIsOffline,
          hasPlayableDownload: localMatch != null,
        )) {
      if (!currentSourceIsOffline && current != null) {
        choices = _uniqueChoices([
          for (final server in current.servers)
            PartyStreamChoice(
              streamIdentity(server.name, server.voiceoverId),
              safeStreamLabel(server.name, server.voiceoverId),
              serverId: server.id,
              voiceoverId: server.voiceoverId,
            ),
        ]);
      }
      return true;
    }

    final bool addonInstalled =
        _ref.read(legacyJsAddonsProvider).byId(descriptor.legacyJsAddonId) !=
        null;
    final WatchPartyResolutionTarget initialTarget = watchPartyResolutionTarget(
      hasPlayableDownload: localMatch != null && rootPath != null,
      addonInstalled: addonInstalled,
    );
    if (initialTarget == WatchPartyResolutionTarget.local &&
        localMatch != null &&
        rootPath != null) {
      final DownloadedEpisode episode = localMatch.episode;
      final MediaPlaybackItem localItem = buildOfflinePlaybackItem(
        episode: episode,
        rootPath: rootPath,
        moduleEpisodes: offlineModuleEpisodesFor(episode, snapshot),
        startPosition: position,
        startPolicy: PlaybackStartPolicy.explicitPosition,
      );
      bool localReady = false;
      try {
        localReady = await _loadAndWait(
          playback,
          localItem,
          generation: generation,
        );
      } on Object {
        if (!_isCurrent(generation)) return false;
        // A local file can disappear or become unreadable after the registry
        // check. Continue once through the normal online resolver.
      }
      if (!_isCurrent(generation)) return false;
      if (localReady) return true;
    }

    final WatchPartyResolutionTarget fallbackTarget =
        watchPartyResolutionTarget(
          hasPlayableDownload: false,
          addonInstalled: addonInstalled,
        );
    if (fallbackTarget == WatchPartyResolutionTarget.missingAddon) {
      throw const WatchPartySourceUnavailable(watchPartyMissingAddonError);
    }

    late final MediaPlaybackItem onlineItem;
    try {
      final access = await _ref.read(legacyAddonAccessProvider.future);
      if (!_isCurrent(generation)) return false;
      final addon = _ref
          .read(legacyJsAddonsProvider)
          .byId(descriptor.legacyJsAddonId);
      if (addon == null) {
        throw const WatchPartySourceUnavailable(watchPartyMissingAddonError);
      }
      if (!addon.enabled || !access.allows(addon.id)) {
        throw const WatchPartySourceUnavailable(watchPartyDisabledAddonError);
      }
      onlineItem = await _buildOnlinePlaybackItem(
        descriptor,
        addon: addon,
        generation: generation,
        refresh: forceReload,
        startPosition: position,
        initialQualityId: syncQuality ? descriptor.qualityId : null,
      );
    } on Object {
      if (!_isCurrent(generation)) return false;
      rethrow;
    }
    if (!_isCurrent(generation)) return false;
    late final bool onlineReady;
    try {
      onlineReady = await _loadAndWait(
        playback,
        onlineItem,
        generation: generation,
      );
    } on Object {
      if (!_isCurrent(generation)) return false;
      rethrow;
    }
    if (!_isCurrent(generation)) return false;
    if (!onlineReady) {
      throw const WatchPartySourceUnavailable(watchPartyPlaybackFailedError);
    }
    return true;
  }

  bool _isSameEpisode(MediaPlaybackItem item, SourceDescriptor descriptor) {
    if (item.id != descriptor.mediaId &&
        !_sharesExternalMediaId(item.externalIds, descriptor.externalIds)) {
      return false;
    }
    return (item.externalIds[LegacyJsNames.addonId] ?? '') ==
            descriptor.legacyJsAddonId &&
        normalizeDownloadedEpisodeHref(
              item.externalIds[LegacyJsNames.episodeHref] ?? '',
            ) ==
            normalizeDownloadedEpisodeHref(descriptor.legacyJsEpisodeHref) &&
        item.seasonNumber == descriptor.seasonNumber &&
        item.episodeNumber == descriptor.episodeNumber;
  }

  bool _isSameSource(PlaybackState state, SourceDescriptor descriptor) {
    final MediaPlaybackItem? item = state.item;
    if (item == null ||
        state.engine?.state.value.isInitialized != true ||
        !_isSameEpisode(item, descriptor)) {
      return false;
    }
    if (state.error != null) return false;
    if (descriptor.streamKey != null) {
      return watchPartySourceDescriptorFor(state)?.streamKey ==
          descriptor.streamKey;
    }
    final bool offline = state.server?.id == 'offline';
    final String? serverId =
        _cleanId(item.externalIds[offlineOriginServerIdKey]) ??
        (offline ? null : _cleanId(state.server?.id));
    final String? voiceoverId =
        _cleanId(item.externalIds[offlineOriginVoiceoverIdKey]) ??
        (offline ? null : _cleanId(state.voiceover?.id));
    return _sameOptionalId(descriptor.serverId, serverId) &&
        _sameOptionalId(descriptor.voiceoverId, voiceoverId);
  }

  bool _sharesExternalMediaId(
    Map<String, String> left,
    Map<String, String> right,
  ) {
    for (final String key in const <String>[
      'anilist',
      'mal',
      'shikimori',
      'tmdb',
    ]) {
      final String leftId = left[key]?.trim() ?? '';
      final String rightId = right[key]?.trim() ?? '';
      if (leftId.isNotEmpty && leftId == rightId) return true;
    }
    return false;
  }

  bool _sameOptionalId(String? left, String? right) {
    return _cleanId(left) == _cleanId(right);
  }

  Future<MediaPlaybackItem> _buildOnlinePlaybackItem(
    SourceDescriptor descriptor, {
    required LegacyJsInstalledAddon addon,
    required int generation,
    required bool refresh,
    required Duration startPosition,
    required String? initialQualityId,
  }) async {
    final MediaItem media = MediaItem(
      id: descriptor.mediaId,
      title: descriptor.title,
      originalTitle: descriptor.originalTitle,
      overview: '',
      type: descriptor.mediaType,
      year: 0,
      posterUrl: descriptor.posterUrl,
      backdropUrl: descriptor.backdropUrl,
      rating: 0,
      genres: const <String>[],
      sourceProvider: descriptor.legacyJsAddonId,
      externalIds: descriptor.externalIds,
      episodeCount: descriptor.episodeCount,
      statusLabel: '',
    );
    final LegacyJsEpisode episode = LegacyJsEpisode(
      number: descriptor.episodeNumber,
      href: descriptor.legacyJsEpisodeHref,
      title: '',
      image: '',
      description: '',
      duration: '',
      raw: <String, dynamic>{'season': descriptor.seasonNumber},
    );

    final request = LegacyJsStreamRequest(
      addonId: addon.id,
      episode: episode,
      voiceover: descriptor.voiceoverId,
    );
    final provider = legacyJsStreamBundleProvider(request);
    // A cached success may contain expired links. Refresh only this request.
    if (refresh || (_ref.exists(provider) && _ref.read(provider).hasError)) {
      invalidateLegacyJsStreamCaches(_ref.invalidate, request);
    }
    NormalizedStreamBundle bundle;
    try {
      bundle = await _ref.read(provider.future);
    } on LegacyJsAddonException catch (error) {
      final host = error.directHost;
      throw WatchPartySourceUnavailable(
        error.message,
        directPlayback: legacyWebAvailable && host != null && host.isNotEmpty
            ? WatchPartyDirectPlaybackOffer(addon, media, host)
            : null,
      );
    }
    final String? requestedServerId = _cleanId(descriptor.serverId);
    if (_isCurrent(generation)) {
      choices = _uniqueChoices([
        for (final s in bundle.availableServers)
          PartyStreamChoice(
            serverIdentity(s),
            safeStreamLabel(s.title, s.voiceoverId),
            serverId: s.id,
            voiceoverId: s.voiceoverId,
          ),
      ]);
    }
    if (descriptor.streamKey != null || requestedServerId != null) {
      final selectedServer = descriptor.streamKey != null
          ? exactStream(bundle, descriptor.streamKey!)
          : _serverById(bundle.availableServers, requestedServerId!);
      if (selectedServer == null) {
        throw const WatchPartySourceUnavailable(
          watchPartySourceUnavailableError,
        );
      }
      bundle = bundle.withServer(selectedServer);
    }

    return MediaPlaybackItem.fromBundle(
      bundle,
      media,
      descriptor.seasonNumber,
      startPosition: _opening?.position ?? startPosition,
      startPolicy: PlaybackStartPolicy.explicitPosition,
      ignoreProgress: false,
      initialQualityId: initialQualityId,
      initialVoiceoverId: descriptor.voiceoverId,
      useBundleSelectedVoiceover: false,
    );
  }

  List<PartyStreamChoice> _uniqueChoices(List<PartyStreamChoice> choices) {
    final seen = <String>{};
    final ambiguous = {
      for (final s in choices)
        if (!seen.add(s.key)) s.key,
    };
    return choices
        .where((s) => !ambiguous.contains(s.key))
        .toList(growable: false);
  }

  NormalizedServer? _serverById(
    List<NormalizedServer> servers,
    String serverId,
  ) {
    for (final NormalizedServer server in servers) {
      if (_cleanId(server.id) == serverId) return server;
    }
    return null;
  }

  String? _cleanId(String? value) {
    final String clean = value?.trim() ?? '';
    return clean.isEmpty ? null : clean;
  }

  Future<bool> _loadAndWait(
    PlaybackController playback,
    MediaPlaybackItem item, {
    required int generation,
  }) async {
    if (!_isCurrent(generation)) return false;
    if (_ref.read(playbackControllerProvider).item == null &&
        _ref.read(playerHostProvider).session == null) {
      final BuildContext? context = rootNavigatorKey.currentContext;
      if (context == null || !context.mounted) {
        throw const WatchPartySourceUnavailable(watchPartyPlaybackFailedError);
      }
      unawaited(openPlayer(context, item));
    } else {
      await playback.load(item);
    }

    for (int attempt = 0; attempt < 120; attempt++) {
      if (!_isCurrent(generation)) return false;
      final PlaybackState state = _ref.read(playbackControllerProvider);
      if (isSamePlaybackRouteItem(state.item, item)) {
        if (state.engine?.state.value.isInitialized == true) return true;
        if (!state.loading && state.error != null) return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  Future<bool> _align(int generation) async {
    final playback = _ref.read(playbackControllerProvider.notifier);
    for (int attempt = 0; attempt < 40; attempt++) {
      if (!_isCurrent(generation)) return false;
      if (_ref
              .read(playbackControllerProvider)
              .engine
              ?.state
              .value
              .isInitialized ==
          true) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!_isCurrent(generation)) return false;
    final target = _opening!;
    if ((playback.currentEnginePosition - target.position).abs() >
        const Duration(seconds: 3)) {
      await playback.applyRemoteSeek(target.position);
    }
    if (!_isCurrent(generation)) return false;
    await playback.applyRemoteSpeed(
      target.speed,
      temporary: target.temporarySpeedActive,
    );
    if (!_isCurrent(generation)) return false;
    if (_opening!.playing) {
      await playback.applyRemotePlay();
    } else {
      await playback.applyRemotePause();
    }
    return _isCurrent(generation);
  }

  bool _isCurrent(int generation) =>
      _ref.mounted && _guard.isCurrent(generation);
}

bool shouldReuseCurrentWatchPartySource({
  required bool sameCurrentSource,
  required bool currentSourceIsOffline,
  required bool hasPlayableDownload,
}) {
  if (!sameCurrentSource) return false;
  return currentSourceIsOffline || !hasPlayableDownload;
}
