import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/anilist_models.dart';
import '../../addons/data/legacy_js_bridge.dart';
import '../../notifications/web_airing.dart';
import '../../player/application/discord_connection.dart';
import '../../settings/application/settings_state.dart';
import '../../watch_party/application/watch_party_connection_settings.dart';
import '../../watch_party/domain/watch_party_models.dart';
import '../data/legacy_js_pairing_stub.dart'
    if (dart.library.js_interop) '../data/legacy_js_pairing_web.dart';
import '../data/sealed_connections.dart';

final connectionTransferProvider = Provider(ConnectionTransfer.new);

class ConnectionTransfer {
  ConnectionTransfer(this.ref);
  final Ref ref;

  Future<ConnectionData?> capture(ConnectionGroup group) async {
    final settings = ref.read(settingsProvider.notifier);
    await settings.ready;
    final s = ref.read(settingsProvider);
    switch (group) {
      case ConnectionGroup.trackers:
        final accounts = settings.connectedAniListAccounts();
        final mal = settings.malSnapshot, shiki = settings.shikimoriSnapshot;
        if (accounts.isEmpty &&
            !mal.hasSession &&
            !shiki.hasSession &&
            !mal.useCustomCredentials &&
            !shiki.useCustomCredentials) {
          return null;
        }
        return {
          'accounts': accounts.map((a) => a.toJson()).toList(),
          'active': s.anilistViewerId,
          if (s.anilistViewerId == null) ...{
            'mal': mal.toJson(),
            'shiki': shiki.toJson(),
          },
          'mobile': s.anilistMobileClientId,
          'desktop': s.anilistDesktopClientId,
        };
      case ConnectionGroup.tmdb:
        if (s.tmdbReadAccessToken.isEmpty) return null;
        return {'token': s.tmdbReadAccessToken, 'enabled': s.tmdbUseCustomKey};
      case ConnectionGroup.fanart:
        if (s.fanartTvApiKey.isEmpty) return null;
        return {'key': s.fanartTvApiKey};
      case ConnectionGroup.tvdb:
        if (s.tvdbApiKey.isEmpty) return null;
        return {
          'key': s.tvdbApiKey,
          'pin': s.tvdbSubscriberPin,
          'enabled': s.tvdbEnabled,
        };
      case ConnectionGroup.watchParty:
        return ref
            .read(watchPartyConnectionSettingsProvider.notifier)
            .capture();
      case ConnectionGroup.legacyWeb:
        return readLegacyJsPairing();
      case ConnectionGroup.webPush:
        return readWebPushPairing();
      case ConnectionGroup.discord:
        await ref.read(discordConnectionProvider.notifier).ready;
        final discord = ref.read(discordConnectionProvider);
        // An unreadable store must not look like a sign-out.
        if (discord.session == null && discord.failed) {
          throw StateError('Discord sign-in unavailable');
        }
        final session = discord.session;
        if (session == null) return null;
        return {...session.toJson(), 'enabled': s.discordRpcEnabled};
    }
  }

  Future<void> restore(
    ConnectionGroup group,
    ConnectionData data,
    bool Function() current,
  ) async {
    final settings = ref.read(settingsProvider.notifier);
    await settings.ready;
    if (!current()) throw StateError('Account changed');
    switch (group) {
      case ConnectionGroup.trackers:
        final saved = (data['accounts'] as List)
            .cast<ConnectionData>()
            .map(AniListSavedAccount.fromJson)
            .toList();
        if (saved.any((e) => e.viewerId <= 0 || e.accessToken.isEmpty)) {
          throw const FormatException();
        }
        final active = data['active'] as int?;
        if (active != null && !saved.any((e) => e.viewerId == active)) {
          throw const FormatException();
        }
        await settings.importTrackerConnections(
          saved,
          active,
          mobile: data['mobile'] as String,
          desktop: data['desktop'] as String,
          mal: active == null
              ? TrackerConnectionSnapshot.fromJson(
                  data['mal'] as ConnectionData,
                )
              : null,
          shiki: active == null
              ? TrackerConnectionSnapshot.fromJson(
                  data['shiki'] as ConnectionData,
                )
              : null,
        );
      case ConnectionGroup.tmdb:
        await settings.importMetadataCredentials(
          tmdb: data['token'] as String,
          enabled: data['enabled'] as bool,
        );
      case ConnectionGroup.fanart:
        await settings.importMetadataCredentials(fanart: data['key'] as String);
      case ConnectionGroup.tvdb:
        await settings.importMetadataCredentials(
          tvdb: data['key'] as String,
          pin: data['pin'] as String,
          enabled: data['enabled'] as bool,
        );
      case ConnectionGroup.watchParty:
        await ref
            .read(watchPartyConnectionSettingsProvider.notifier)
            .saveRelay(
              data['relayUrl'] as String,
              data['key'] as String,
              mode: WatchPartyConnectionMode.values.byName(
                data['mode'] as String,
              ),
              current: current,
            );
      case ConnectionGroup.legacyWeb:
        if (!kIsWeb ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(data['key'] as String)) {
          throw const FormatException();
        }
        // Existing connect checks the exact Worker origin and signed proof.
        // Import never enables the legacy engine or installs code.
        await legacyJsRequest('connect', {
          'origin': data['origin'] as String,
          'key': data['key'],
        });
      case ConnectionGroup.webPush:
        if (!kIsWeb || data.length != 2) throw const FormatException();
        await restoreWebPushPairing(
          data['origin'] as String,
          data['key'] as String,
          current,
        );
      case ConnectionGroup.discord:
        final session = DiscordSession.fromJson(data);
        final enabled = data['enabled'] as bool;
        await ref.read(discordConnectionProvider.notifier).restore(session);
        if (!current()) throw StateError('Account changed');
        settings.setDiscordRpcEnabled(enabled);
    }
  }
}
