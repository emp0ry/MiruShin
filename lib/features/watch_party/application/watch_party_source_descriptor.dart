import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/platform/legacy_js_names.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/data/legacy_js_addon_store.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../downloads/domain/download_identity.dart';
import '../../player/application/playback_controller.dart';
import '../../player/domain/player_models.dart';
import '../../watch/domain/stream_identity.dart';
import '../domain/watch_party_models.dart';

// The same manifest can be installed from the catalog, a mirror or a file.
// Keep install URLs, Worker settings and the module itself on this device.
String? _fingerprint(LegacyJsAddonManifest manifest) {
  if (manifest.sourceName.isEmpty || manifest.scriptUrl.isEmpty) return null;
  if (manifest.author.name.isEmpty &&
      manifest.baseUrl.isEmpty &&
      Uri.tryParse(manifest.scriptUrl)?.hasAuthority != true) {
    return null;
  }
  final fields = [
    manifest.sourceName,
    manifest.author.name,
    manifest.baseUrl,
    manifest.searchBaseUrl,
    manifest.scriptUrl,
    manifest.type,
    manifest.language,
  ];
  return sha256.convert(utf8.encode(jsonEncode(fields))).toString();
}

/// Prefer the exact install. Older peers only supply the installation ID.
SourceDescriptor watchPartyLocalSource(
  SourceDescriptor source,
  LegacyJsAddonsState addons,
) {
  if (addons.byId(source.legacyJsAddonId) != null) return source;
  final fingerprint = source.legacyJsAddonFingerprint;
  final match = addons.installed.where((addon) {
    if (fingerprint != null) return _fingerprint(addon.manifest) == fingerprint;
    return LegacyJsAddonStore.matchesInstallationId(
      addon,
      source.legacyJsAddonId,
    );
  }).singleOrNull;
  return match == null ? source : source.withAddonId(match.id);
}

SourceDescriptor? watchPartySourceDescriptorFor(
  PlaybackState playback, {
  LegacyJsAddonsState? addons,
}) {
  final MediaPlaybackItem? item = playback.item;
  if (item == null) return null;
  final String addonId = item.externalIds[LegacyJsNames.addonId]?.trim() ?? '';
  final String href = item.externalIds[LegacyJsNames.episodeHref]?.trim() ?? '';
  if (addonId.isEmpty || href.isEmpty) return null;
  final addon = addons?.byId(addonId);

  final bool offline = playback.server?.id == 'offline';
  final String? serverId =
      _nonEmpty(item.externalIds[offlineOriginServerIdKey]) ??
      (offline ? null : _nonEmpty(playback.server?.id));
  final String? voiceoverId =
      _nonEmpty(item.externalIds[offlineOriginVoiceoverIdKey]) ??
      (offline
          ? null
          : _nonEmpty(playback.server?.voiceoverId ?? playback.voiceover?.id));
  final serverTitle = offline
      ? item.externalIds[offlineOriginServerTitleKey]
      : playback.server?.name;
  final String? qualityId =
      _nonEmpty(item.externalIds[offlineOriginQualityIdKey]) ??
      (offline ? null : _nonEmpty(playback.quality?.id));

  return SourceDescriptor(
    mediaId: item.id,
    title: item.title,
    originalTitle: item.originalTitle,
    posterUrl: _safeVisualUrl(
      item.posterUrl,
      fallback: item.externalIds[offlineOriginPosterUrlKey],
    ),
    backdropUrl: _safeVisualUrl(
      item.backdropUrl,
      fallback: item.externalIds[offlineOriginBackdropUrlKey],
    ),
    mediaType: item.mediaType,
    externalIds: <String, String>{
      for (final MapEntry<String, String> entry in item.externalIds.entries)
        if (!entry.key.startsWith('mirushin_offline_') &&
            !_isLocalFileUrl(entry.value))
          entry.key: entry.value,
    },
    legacyJsAddonId: addonId,
    legacyJsAddonFingerprint: addon == null
        ? null
        : _fingerprint(addon.manifest),
    legacyJsEpisodeHref: href,
    seasonNumber: item.seasonNumber,
    episodeNumber: item.episodeNumber,
    streamKey: serverTitle == null
        ? null
        : streamIdentity(serverTitle, voiceoverId),
    serverId: serverId,
    voiceoverId: voiceoverId,
    qualityId: qualityId,
    episodeCount: item.episodeCount,
  );
}

String _safeVisualUrl(String current, {String? fallback}) {
  if (!_isLocalFileUrl(current)) return current;
  final String cleanFallback = fallback?.trim() ?? '';
  return _isLocalFileUrl(cleanFallback) ? '' : cleanFallback;
}

bool _isLocalFileUrl(String value) {
  return Uri.tryParse(value.trim())?.scheme.toLowerCase() == 'file';
}

String? _nonEmpty(String? value) {
  final String clean = value?.trim() ?? '';
  return clean.isEmpty ? null : clean;
}
