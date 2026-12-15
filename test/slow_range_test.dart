import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/data/addon_media_session.dart';

void main() {
  test(
    'slow verified startup and seek through a managed loopback gateway',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final clock = Stopwatch()..start();
      final bytes = <int>[
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        ...List.filled(4084, 0),
      ];
      var calls = 0;
      server.listen((r) async {
        if (r.uri.path.endsWith('/status')) {
          r.response.write(
            jsonEncode({
              'peers': 2,
              'bytesPerSecond': 116992,
              'metadata': true,
              'ready': true,
              'rangeBytes': clock.elapsed.inSeconds * 116992,
              'rangeSize': 4194304,
            }),
          );
        } else {
          calls++;
          final start = calls == 2 ? 4096 : 0;
          expect(r.headers.value('range'), 'bytes=$start-${start + 4095}');
          await Future<void>.delayed(
            Duration(
              seconds: calls == 1
                  ? 33
                  : calls == 2
                  ? 18
                  : 0,
            ),
          );
          r.response.statusCode = 206;
          r.response.contentLength = 4096;
          r.response.headers.set('Content-Type', 'video/mp4');
          r.response.headers.set(
            'Content-Range',
            'bytes $start-${start + 4095}/8192',
          );
          r.response.add(bytes);
        }
        await r.response.close();
      });
      final u = Uri.parse('http://127.0.0.1:${server.port}/largest.media');
      final access = AddonMediaAccess(
        url: u,
        addonOrigin: u.origin,
        allowLocal: true,
        isTorrent: true,
        managedTorrent: true,
      );
      final samples = <TorrentProgress>[];
      final session = await access.open(onProgress: samples.add);
      addTearDown(session.close);
      expect(samples.any((sample) => (sample.piecePercent ?? 0) > 65), isTrue);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(session.uri);
      req.headers.set('Range', 'bytes=4096-8191');
      final res = await req.close();
      expect(res.statusCode, 206);
      expect(await res.fold(<int>[], (List<int> b, c) => b..addAll(c)), bytes);
      expect(calls, greaterThanOrEqualTo(2));
    },
    timeout: const Timeout(Duration(seconds: 85)),
  );
}
