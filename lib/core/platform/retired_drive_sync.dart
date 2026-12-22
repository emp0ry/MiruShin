import 'package:shared_preferences/shared_preferences.dart';

/// Google Drive sync was removed. These names are kept only to delete what it
/// stored on the device and to ignore it in older backups and cloud copies.
abstract final class RetiredDriveSync {
  static const connectionGroup = 'drive';
  static const _doneKey = 'retiredDriveSync.removed.v1';

  static const _secureKeys = <String>[
    'accounts.drive.snapshot.v1',
    'preferences.drive.snapshot.v1',
    'googleDrive.accessToken',
    'googleDrive.refreshToken',
    'googleDrive.expiresAt',
    'googleDrive.accountProfile',
  ];
  static final _servicePrefix = RegExp(
    r'^(accounts|preferences|addons)\.drive\.',
  );

  static bool ownsPreference(String key) =>
      key.startsWith('drive.') ||
      key.startsWith('google.drive.') ||
      key.startsWith('downloads.inventory.') ||
      _servicePrefix.hasMatch(key) ||
      key == 'settings.googleDriveLibrarySyncEnabled';

  /// Runs once per installation. An interrupted run starts again next time.
  static Future<void> removeLeftovers(
    Future<void> Function(String key) deleteCredential,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_doneKey) == true) return;
    for (final key in _secureKeys) {
      await deleteCredential(key);
    }
    for (final key in preferences.getKeys().where(ownsPreference).toList()) {
      await preferences.remove(key);
    }
    await preferences.setBool(_doneKey, true);
  }
}
