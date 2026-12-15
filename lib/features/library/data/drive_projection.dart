import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../addons/domain/addon_sync_models.dart';
import '../../downloads/domain/download_inventory.dart';
import '../../mirushin_id/application/public_addon.dart';
import '../../settings/data/preference_drive_sync_service.dart';
import '../../settings/data/workspace_preferences_store.dart';
import '../../settings/domain/account_sync_models.dart';
import '../../settings/domain/preference_sync_models.dart';

final class DriveOwnerMismatch extends StateError {
  DriveOwnerMismatch()
    : super('This library belongs to a different Drive account.');
}

/// The local profile owns one journal. Changing Google identities requires
/// a separate profile. Disconnecting must not silently reassign that journal.
Future<void> bindDriveOwner(
  SharedPreferences prefs,
  String permissionId,
) async {
  if (permissionId.trim().isEmpty) {
    throw StateError('Drive could not verify this account.');
  }
  const key = 'drive.localOwner.v1';
  final fingerprint = sha256
      .convert(utf8.encode('drive/v1/$permissionId'))
      .toString();
  final saved = prefs.getString(key);
  if (saved != null && saved != fingerprint) {
    throw DriveOwnerMismatch();
  }
  if (saved == null && !await prefs.setString(key, fingerprint)) {
    throw StateError('Drive could not save the account selection.');
  }
}

/// v1 readers and checksums remain valid. Local snapshots can contain fields
/// that must never appear on the wire, including in deletion keys.
abstract final class DriveProjection {
  static AccountReplicaSegment accounts(AccountReplicaSegment s) =>
      AccountReplicaSegment(
        deviceId: s.deviceId,
        revision: s.revision,
        createdAt: s.createdAt,
        accounts: const {},
        tombstones: const {},
        selection: s.selection,
      );
  static bool _allowed(String k) {
    if (k.startsWith(workspacePreferencePrefix)) {
      return RegExp(
        r'^mirushin\.workspace\.v1\.(local|anilist%3A[0-9]+)\.(settings\.(appLanguage|anilistTitleLanguage|anilistLibraryDefaultPage)|anilist\.airingNotificationScope|library\.(anilist|local)\.[a-zA-Z0-9_.-]+)$',
      ).hasMatch(k);
    }
    return PreferenceDriveSyncService.portableKey(k);
  }

  static PreferenceReplicaSegment preferences(PreferenceReplicaSegment s) =>
      PreferenceReplicaSegment(
        deviceId: s.deviceId,
        revision: s.revision,
        createdAt: s.createdAt,
        values: {
          for (final e in s.values.entries)
            if (DownloadInventory.isKey(e.key)
                ? DownloadInventory.valid(e.value.value)
                : _allowed(e.key) && _scalar(e.value.value))
              e.key: e.value,
        },
        tombstones: {
          for (final e in s.tombstones.entries)
            if (_allowed(e.key)) e.key: e.value,
        },
      );
  static bool _scalar(Object? v) =>
      v is bool ||
      (v is num && v.isFinite) ||
      (v is String &&
          v.length <= 128 &&
          !RegExp(r'[:/?#@=&%\\{}]').hasMatch(v)) ||
      (v is List &&
          v.length <= 64 &&
          v.every((e) => e is String && _scalar(e)));

  /// Only conventional unconfigured public root documents. Never infer
  /// safety by looking for a few known token parameter names.
  static bool rootDocument(String url) =>
      PublicAddon.safeRoot(url) &&
      RegExp(
        r'^https://[a-z0-9.-]+/(manifest|modules|index)\.json$',
      ).hasMatch(url) &&
      Uri.tryParse(url)?.host.contains('.') == true;
  static AddonReplicaSegment addons(AddonReplicaSegment s) =>
      AddonReplicaSegment(
        deviceId: s.deviceId,
        revision: s.revision,
        createdAt: s.createdAt,
        addons: {
          for (final e in s.addons.entries)
            if (rootDocument(e.key) && e.value.value['manifestUrl'] == e.key)
              e.key: AddonSyncValue(
                version: e.value.version,
                value: {
                  'manifestUrl': e.key,
                  'enabled': false,
                  'order': e.value.value['order'] is int
                      ? e.value.value['order']
                      : 0,
                },
              ),
        },
        addonTombstones: {
          for (final e in s.addonTombstones.entries)
            if (rootDocument(e.key)) e.key: e.value,
        },
        sources: {
          for (final e in s.sources.entries)
            if (rootDocument(e.key) && e.value.value['url'] == e.key)
              e.key: AddonSyncValue(
                version: e.value.version,
                value: {
                  'url': e.key,
                  'name': '',
                  'id': sha256
                      .convert(utf8.encode(e.key))
                      .toString()
                      .substring(0, 16),
                  'addedAt': e.value.version.changedAt
                      .toUtc()
                      .toIso8601String(),
                },
              ),
        },
        sourceTombstones: {
          for (final e in s.sourceTombstones.entries)
            if (rootDocument(e.key)) e.key: e.value,
        },
      );
}
