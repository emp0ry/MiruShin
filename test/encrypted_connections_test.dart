import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/core/responsive/app_viewport.dart';
import 'package:mirushin/features/mirushin_id/data/sealed_connections.dart';
import 'package:mirushin/features/settings/presentation/third_party_licenses.dart';

import 'support/web_push_bridge_stub.dart'
    if (dart.library.js_interop) 'support/web_push_bridge_browser.dart';

void main() {
  webPushBridgeTests();
  test(
    'authenticated connection transfer isolates user, key and revision',
    () async {
      final key = SealedConnections.generateKey();
      const data = {
        ConnectionGroup.fanart: {'key': 'sample-secret'},
        ConnectionGroup.trackers: {'name': 'ユーザー'},
      };
      final a = await SealedConnections.seal(key, 'alpha', 1, data);
      final b = await SealedConnections.seal(key, 'alpha', 1, data);
      expect(a, isNot(b));
      expect(a, isNot(contains('sample-secret')));
      expect(await SealedConnections.open(key, 'alpha', 1, a), data);
      for (final (k, user, rev, value) in [
        (key, 'beta', 1, a),
        (key, 'alpha', 2, a),
        (SealedConnections.generateKey(), 'alpha', 1, a),
        (key, 'alpha', 1, a.replaceRange(8, 9, a[8] == 'A' ? 'B' : 'A')),
        ('wrong', 'alpha', 1, a),
      ]) {
        await expectLater(
          SealedConnections.open(k, user, rev, value),
          throwsA(anything),
        );
      }
      await expectLater(
        SealedConnections.seal(key, 'alpha', 2, {
          ConnectionGroup.legacyWeb: {'key': 'x' * 50000},
        }),
        throwsFormatException,
      );
    },
  );
  test('phone insets merge once and the keyboard covers bottom padding', () {
    const safe = EdgeInsets.only(top: 62, bottom: 34);
    final data = withBrowserInsets(
      const MediaQueryData(viewPadding: safe),
      safe,
    );
    expect(data.padding, safe);
    final keyboard = withBrowserInsets(
      data.copyWith(viewInsets: const EdgeInsets.only(bottom: 340)),
      safe,
    );
    expect(keyboard.viewPadding, safe);
    expect(keyboard.padding, const EdgeInsets.only(top: 62));
    expect(
      withBrowserInsets(const MediaQueryData(), EdgeInsets.zero).padding,
      EdgeInsets.zero,
    );
  });
  test('license index preserves all shared and separate notices', () async {
    final one = LicenseEntryWithLineBreaks(['z', 'b'], 'first');
    final two = LicenseEntryWithLineBreaks(['Boo', 'b'], 'second');
    final index = await indexLicenses(Stream.fromIterable([one, two]));
    expect(index.keys, ['b', 'Boo', 'z']);
    expect(index['b'], [one, two]);
    expect(index['z'], [one]);
  });
}
