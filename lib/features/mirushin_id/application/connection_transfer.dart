import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/platform/tv_platform.dart';
import '../../../core/security/app_secure_storage.dart';
import '../../../shared/models/anilist_models.dart';
import '../../addons/data/legacy_js_bridge.dart';
import '../../library/application/google_drive_sync_controller.dart';
import '../../library/data/google_drive_native_auth.dart';
import '../../library/data/google_drive_oauth_service.dart';
import '../../notifications/web_airing.dart';
import '../../settings/application/settings_state.dart';
import '../../watch_party/application/watch_party_connection_settings.dart';
import '../../watch_party/domain/watch_party_models.dart';
import '../data/legacy_js_pairing_stub.dart'
    if (dart.library.js_interop) '../data/legacy_js_pairing_web.dart';
import '../data/sealed_connections.dart';

final connectionTransferProvider = Provider(ConnectionTransfer.new);

class DriveLoginRequired implements Exception {
  const DriveLoginRequired();
}

class ConnectionTransfer {
  ConnectionTransfer(this.ref);
  final Ref ref;
  final _store = const AppSecureStorage();

  String get _driveClient => kIsWeb
      ? 'browser'
      : TvPlatform.isAndroidTv || GoogleDriveNativeAuthService.isSupported
      ? 'tv'
      : 'desktop';

  Future<ConnectionData?> capture(ConnectionGroup group) async {
    final settings = ref.read(settingsProvider.notifier);
    await settings.ready;
    final s = ref.read(settingsProvider);
    switch (group) {
      case ConnectionGroup.trackers:
        final accounts = settings.driveAniListAccounts();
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
      case ConnectionGroup.drive:
        final raw = await _store.readGoogleDriveAccountProfile();
        if (raw == null || raw.isEmpty) return null;
        final profile = jsonDecode(raw) as ConnectionData;
        final access = await _store.readGoogleDriveAccessToken();
        final expires = await _store.readGoogleDriveExpiresAt();
        final refresh = kIsWeb
            ? null
            : await _store.readGoogleDriveRefreshToken();
        if (profile['id'] is! String ||
            (profile['id'] as String).isEmpty ||
            ((access ?? '').isEmpty && (refresh ?? '').isEmpty)) {
          return null;
        }
        return {
          'id': profile['id'],
          'email': profile['email'],
          'client': _driveClient,
          'access': access ?? '',
          'expires': expires?.toUtc().toIso8601String(),
          if (refresh != null && refresh.isNotEmpty) 'refresh': refresh,
        };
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
      case ConnectionGroup.drive:
        final account = data['id'] as String;
        final local = await ref.read(googleDriveSyncControllerProvider.future);
        if (!current() || account.isEmpty) throw StateError('Account changed');
        if (local.connected) {
          if (local.account?.id != account) {
            throw StateError('Drive account mismatch');
          }
          return;
        }
        // A browser session cannot use a refresh token from another client.
        final refresh = !kIsWeb && data['client'] == _driveClient
            ? data['refresh'] as String? ?? ''
            : '';
        final expires = DateTime.tryParse(data['expires'] as String? ?? '');
        final access = data['access'] as String;
        GoogleDriveTokenBundle tokens;
        if (access.isNotEmpty &&
            expires != null &&
            expires.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
          tokens = GoogleDriveTokenBundle(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: expires,
          );
        } else if (refresh.isNotEmpty) {
          tokens = await GoogleDriveOAuthService().refresh(
            refreshToken: refresh,
            television: _driveClient == 'tv',
          );
        } else {
          throw const DriveLoginRequired();
        }
        if (!current()) throw StateError('Account changed');
        await ref
            .read(googleDriveSyncControllerProvider.notifier)
            .connect(tokens, expectedOwner: account);
    }
  }
}
