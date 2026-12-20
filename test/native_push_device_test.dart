import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mirushin/features/notifications/inbox_event.dart';
import 'package:mirushin/features/notifications/native_push_device.dart';

void main() {
  const origin = 'https://personal.example.workers.dev';
  final key = 'a' * 64;
  test(
    'receiver uses a private signed device and verifies its Worker',
    () async {
      final device = PushDevice(address: '$origin/', key: key, viewer: 42);
      final other = PushDevice(address: origin, key: key, viewer: 42);
      expect(device.id, isNot(other.id));
      final hmac = Hmac(sha256, utf8.encode(key));
      final transport = MockClient((req) async {
        expect(req.followRedirects, isFalse);
        expect(req.headers['Authorization'], isNull);
        expect(req.body, isNot(contains(key)));
        final sig = hmac.convert(utf8.encode('POST\n${req.url}\n${req.body}'));
        expect(req.headers['X-Push-Signature'], sig.toString());
        final body = jsonDecode(req.body) as Map;
        expect(body['device'], device.id);
        if (req.url.path == '/v1/pair') {
          final public = 'B' * 87;
          return http.Response(
            jsonEncode({
              'publicKey': public,
              'proof': hmac
                  .convert(utf8.encode('paired\n$sig\n$public'))
                  .toString(),
            }),
            200,
          );
        }
        expect(body['inbox'], {
          'viewer': 42,
          'types': ['RELATED_MEDIA_ADDITION'],
        });
        return http.Response('', 204);
      });
      expect(await device.send('pair', transport: transport), 200);
      expect(
        await device.send(
          'watch',
          transport: transport,
          events: {InboxEvent.related, InboxEvent.airing},
        ),
        204,
      );
      await expectLater(
        device.send(
          'pair',
          transport: MockClient((_) async => http.Response('{}', 200)),
        ),
        throwsFormatException,
      );
    },
  );
  test('only an exact personal Worker origin can receive a registration', () {
    for (final address in [
      'https://elsewhere.com',
      'http://a.b.workers.dev',
      'https://a.b.workers.dev:8080',
      '$origin/path',
      '$origin?query',
      '$origin#x',
      'https://user@a.b.workers.dev',
    ]) {
      expect(() => PushDevice.validate(address), throwsFormatException);
    }
  });
}
