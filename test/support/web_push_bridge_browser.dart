import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/notifications/web_airing.dart';
import 'package:web/web.dart' as web;

void webPushBridgeTests() {
  test(
    'encrypted projection and verified restore use a live consent callback',
    () async {
      const storage = 'mirushin.airing.connection.v1';
      const address = 'https://push.demo.workers.dev';
      final key = 'ab' * 32;
      var calls = 0;
      var active = true;
      Future<JSString> invoke(
        JSString op,
        JSString viewer,
        JSString data,
        JSFunction current,
      ) async {
        calls++;
        expect(op.toDart, 'restore');
        expect(viewer.toDart, '');
        expect(jsonDecode(data.toDart), {'address': address, 'key': key});
        final allowed = (current.callAsFunction(null) as JSBoolean).toDart;
        expect(allowed, isTrue);
        return 'restored'.toJS;
      }

      globalContext['miruAiring'] = JSObject()
        ..['status'] = (() => 'off'.toJS).toJS
        ..['address'] = (() => address.toJS).toJS
        ..['call'] =
            ((JSString op, JSString viewer, JSString data, JSFunction check) =>
                    invoke(op, viewer, data, check).toJS)
                .toJS;
      expect(readWebPushPairing(), isNull);
      web.window.localStorage.setItem(
        storage,
        jsonEncode({
          'origin': address,
          'key': key,
          'updated': 3,
          'device': 'local-device',
          'publicKey': 'local-only',
          'viewer': 42,
          'times': [123],
        }),
      );
      addTearDown(() => web.window.localStorage.removeItem(storage));
      expect(readWebPushPairing(), {'origin': address, 'key': key});
      await restoreWebPushPairing(address, key, () => active);
      active = false;
      await expectLater(
        restoreWebPushPairing(address, key, () => active),
        throwsStateError,
      );
      await expectLater(
        restoreWebPushPairing(address, '', () => true),
        throwsFormatException,
      );
      expect(calls, 1);
    },
  );
}
