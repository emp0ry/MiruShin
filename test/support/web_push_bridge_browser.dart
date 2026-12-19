import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/notifications/web_airing.dart';

void webPushBridgeTests() {
  test(
    'encrypted projection and verified restore use a live consent callback',
    () async {
      String stored = '';
      const address = 'https://push.demo.workers.dev';
      final key = 'ab' * 32;
      var calls = 0;
      var active = true;
      Future<JSString> invoke(
        JSString op,
        JSString viewer,
        JSString data,
        JSFunction? current,
      ) async {
        if (op.toDart == 'export') return stored.toJS;
        calls++;
        expect(op.toDart, 'restore');
        expect(viewer.toDart, '');
        expect(jsonDecode(data.toDart), {'address': address, 'key': key});
        final allowed = (current!.callAsFunction(null) as JSBoolean).toDart;
        expect(allowed, isTrue);
        return 'restored'.toJS;
      }

      globalContext['miruAiring'] = JSObject()
        ..['status'] = (() => 'off'.toJS).toJS
        ..['address'] = (() => address.toJS).toJS
        ..['call'] =
            ((
                  JSString op,
                  JSString viewer,
                  JSString data, [
                  JSFunction? check,
                ]) => invoke(op, viewer, data, check).toJS)
                .toJS;
      expect(await readWebPushPairing(), isNull);
      stored = jsonEncode({
        'origin': address,
        'key': key,
        'device': 'local-device',
        'viewer': 42,
        'times': [123],
      });
      expect(await readWebPushPairing(), {'origin': address, 'key': key});
      stored = 'failed';
      await expectLater(readWebPushPairing(), throwsFormatException);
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
