import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/data/native_player_service.dart';

class _RealHttpClientOverrides extends HttpOverrides {}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mirushin/native_player');

  test(
    'downloaded HLS stays available throughout its native PiP session',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mirushin_native_pip_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final manifest = File('${directory.path}/index.m3u8');
      await manifest.writeAsString(
        '#EXTM3U\n#EXTINF:4,\nchunk.ts\n#EXT-X-ENDLIST\n',
      );
      await File('${directory.path}/chunk.ts').writeAsString('local data');

      final messenger = binding.defaultBinaryMessenger;
      NativePlayerService.init();
      late Uri nativeUrl;
      late int session;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'present');
        final args = (call.arguments as Map).cast<String, Object?>();
        nativeUrl = Uri.parse(args['url'] as String);
        session = args['sessionId'] as int;
        expect(args['headers'], isEmpty);
        expect(args['playbackRate'], 2.5);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Future<void> nativeEvent(String method, int sessionId) async {
        final reply = Completer<ByteData?>();
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall(method, {'sessionId': sessionId}),
          ),
          reply.complete,
        );
        await reply.future;
      }

      await NativePlayerService.present(
        url: manifest.uri.toString(),
        headers: const {'referer': 'https://example.invalid'},
        positionMs: 0,
        playbackRate: 2.5,
        volume: 1,
        wasPlaying: true,
        title: 'Downloaded episode',
      );
      addTearDown(() => nativeEvent('dismissed', session));
      expect(nativeUrl.scheme, 'http');
      expect(nativeUrl.host, InternetAddress.loopbackIPv4.address);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _RealHttpClientOverrides(),
      );
      addTearDown(() => client.close(force: true));

      final playlist = await (await client.getUrl(nativeUrl)).close();
      expect(playlist.statusCode, HttpStatus.ok);
      await playlist.drain<void>();
      await nativeEvent('dismissed', session - 1);
      await nativeEvent('pipRestored', session);
      expect(NativePlayerService.isActive, isTrue);

      final segment = await (await client.getUrl(
        nativeUrl.resolve('chunk.ts'),
      )).close();
      expect(segment.statusCode, HttpStatus.ok);
      await segment.drain<void>();

      await nativeEvent('completed', session);
      expect(NativePlayerService.isActive, isFalse);
      await expectLater(
        Socket.connect(nativeUrl.host, nativeUrl.port),
        throwsA(isA<SocketException>()),
      );
    },
  );
}
