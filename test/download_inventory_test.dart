import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/downloads/domain/download_inventory.dart';
import 'package:mirushin/features/downloads/domain/download_models.dart';
import 'package:mirushin/features/library/data/drive_projection.dart';
import 'package:mirushin/features/settings/domain/preference_sync_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  DownloadedEpisode item(int id, {String status = 'completed'}) =>
      DownloadedEpisode.fromJson({
        'status': status,
        'episodeNumber': 10.5,
        'seasonNumber': 2,
        'episodeHref': 'https://demo.test/?credential=secret',
        'relDir': 'private-path',
        'episodeData': {'cookie': 'private-cookie'},
        'media': {
          'type': 'manga',
          'externalIds': {'mal': '$id'},
          'title': 'private-title',
        },
      });
  test(
    'only completed numeric references travel, in a separate inventory',
    () async {
      SharedPreferences.setMockInitialValues({});
      await DownloadInventory.record([
        item(123),
        item(123),
        item(456, status: 'failed'),
      ]);
      final p = await SharedPreferences.getInstance();
      final key = p.getKeys().singleWhere(DownloadInventory.isKey);
      expect(p.getStringList(key), ['mal.manga.123.2.10.5']);
      expect(await DownloadInventory.otherDevices(), isEmpty);
      final wire = DriveProjection.preferences(
        PreferenceReplicaSegment.fromPayload({
          'values': {
            key: {'value': p.getStringList(key)},
            'downloads.inventory.v1.000000000000000000000000': {
              'value': ['secret'],
            },
          },
        }),
      );
      expect(wire.values.keys, [key]);
      expect(wire.encode(), isNot(contains('private')));
      SharedPreferences.setMockInitialValues({key: p.getStringList(key)!});
      await DownloadInventory.record([item(567)]);
      expect(await DownloadInventory.otherDevices(), ['mal.manga.123.2.10.5']);
      await DownloadInventory.record([]);
      expect(await DownloadInventory.otherDevices(), hasLength(1));
    },
  );
  test('bounds and structural allowlist apply to both backup directions', () {
    final refs = DownloadInventory.encode(
      List.generate(2200, (i) => item(i + 1)),
    );
    expect(refs, hasLength(2048));
    expect(DownloadInventory.valid(refs), isTrue);
    for (final bad in [
      [...refs, refs.first],
      ['mal.manga.1.1.2?token'],
      ['mal.manga.12.2.2.77777'],
      ['https://demo.test/a'],
      [1],
      false,
    ]) {
      expect(DownloadInventory.valid(bad), isFalse);
    }
  });
}
