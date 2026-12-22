import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/platform/legacy_js_names.dart';
import 'package:mirushin/features/addons/domain/addon_sync_models.dart';
import 'package:mirushin/features/library/data/drive_projection.dart';
import 'package:mirushin/features/settings/domain/account_sync_models.dart';
import 'package:mirushin/features/settings/domain/preference_sync_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'a different permission id cannot take over an existing local journal',
    () async {
      SharedPreferences.setMockInitialValues({});
      final p = await SharedPreferences.getInstance();
      await bindDriveOwner(p, 'owner-a');
      expect(p.getString('drive.localOwner.v1'), isNot(contains('owner-a')));
      await expectLater(bindDriveOwner(p, 'owner-b'), throwsStateError);
      await expectLater(bindDriveOwner(p, ''), throwsStateError);
      await bindDriveOwner(p, 'owner-a');
    },
  );
  test(
    'transport removes old account and preference secrets without breaking v1 decoders',
    () {
      final old = AccountReplicaSegment.fromPayload({
        'accounts': {
          '1': {
            'value': {'accessToken': 'private-a'},
          },
        },
        'selection': {'viewerId': 1},
      });
      expect(AccountReplicaSegment.decode(old.encode()).accounts, isNotEmpty);
      final wire = DriveProjection.accounts(old).encode();
      expect(wire, isNot(contains('private-a')));
      expect(AccountReplicaSegment.decode(wire).selection?.viewerId, 1);
      final settings = PreferenceReplicaSegment.fromPayload({
        'values': {
          'settings.themeMode': {'value': 'oled'},
          'player.v2.playbackSpeed': {'value': 1.5},
          'secure.tmdb.readAccessToken': {'value': 'private-b'},
          LegacyJsNames.workerUrlKey: {
            'value': 'https://example.test/private-c',
          },
          'mirushin.workspace.v1.local.library.local.providers': {
            'value': ['https://demo.test/?key=private-d'],
          },
        },
      });
      final safe = DriveProjection.preferences(settings).encode();
      expect(safe, isNot(contains('private-')));
      expect(
        PreferenceReplicaSegment.decode(safe).values.keys,
        unorderedEquals(['settings.themeMode', 'player.v2.playbackSpeed']),
      );
    },
  );
  test(
    'configured and offline addons and deletion keys are never re-exported',
    () {
      const valid = 'https://catalog.example/manifest.json';
      final map = {
        for (final url in [
          valid,
          'https://catalog.example/private-a/manifest.json',
          'https://u:private-b@x/manifest.json',
          'https://catalog.example/manifest.json?key=private-c',
          'mirushin-local-addon://private-d',
        ])
          url: {
            'value': {
              'manifestUrl': url,
              'enabled': true,
              'localFiles': 'private-e',
              'headers': 'private-f',
            },
          },
      };
      final wire = DriveProjection.addons(
        AddonReplicaSegment.fromPayload({
          'addons': map,
          'sourceTombstones': map,
        }),
      ).encode();
      expect(wire, isNot(contains('private-')));
      final restored = AddonReplicaSegment.decode(wire);
      expect(restored.addons.keys, [valid]);
      expect(restored.addons[valid]!.value['enabled'], false);
    },
  );
}
