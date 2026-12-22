import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/retired_drive_sync.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Drive leftovers are deleted once and other data stays', () async {
    SharedPreferences.setMockInitialValues({
      'drive.localOwner.v1': 'a',
      'google.drive.lastFullSyncAt.v1': 'a',
      'accounts.drive.pending.v1': true,
      'preferences.drive.processed.v1': 'a',
      'addons.drive.snapshot.v1': 'a',
      'downloads.inventory.anime': ['a'],
      'settings.googleDriveLibrarySyncEnabled': true,
      'settings.themeMode': 'dark',
      'downloads.entries': 'kept',
    });
    final deleted = <String>[];
    await expectLater(
      RetiredDriveSync.removeLeftovers((_) async => throw StateError('locked')),
      throwsStateError,
    );
    await RetiredDriveSync.removeLeftovers((key) async => deleted.add(key));
    expect(deleted, contains('googleDrive.refreshToken'));
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getKeys(), {
      'settings.themeMode',
      'downloads.entries',
      'retiredDriveSync.removed.v1',
    });
    deleted.clear();
    await RetiredDriveSync.removeLeftovers((key) async => deleted.add(key));
    expect(deleted, isEmpty);
  });

  test('an older encrypted copy opens without its Drive login', () async {
    final key = SealedConnections.generateKey();
    String encode(List<int> bytes) =>
        base64Url.encode(bytes).replaceAll('=', '');
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(
        jsonEncode({
          'drive': {'email': 'a'},
          'fanart': {'key': 'b'},
        }),
      ),
      secretKey: SecretKey(
        base64Url.decode(base64Url.normalize(key.substring(4))),
      ),
      aad: utf8.encode('mirushin/connections/v1/owner/3'),
    );
    final data = await SealedConnections.open(
      key,
      'owner',
      3,
      'v1.${encode(box.concatenation())}',
    );
    expect(data.keys, [ConnectionGroup.fanart]);
  });
}
