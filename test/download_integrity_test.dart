import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/downloads/data/download_engine.dart';
import 'package:mirushin/features/downloads/data/download_integrity.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory output;
  late HttpServer server;
  late String origin;
  late DownloadEngine engine;

  setUp(() async {
    output = await Directory.systemTemp.createTemp(
      'mirushin-download-integrity-',
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = 'http://127.0.0.1:${server.port}';
    engine = DownloadEngine();
  });

  tearDown(() async {
    await server.close(force: true);
    await output.delete(recursive: true);
  });

  File artifact(String name) => File(p.join(output.path, name));
  Future<void> downloadPlaylist() => engine.downloadHls(
    playlistUrl: '$origin/index.m3u8',
    headers: const {},
    dirPath: output.path,
    cancelToken: CancelToken(),
  );

  test('rotating HLS keys and maps keep distinct local resources', () async {
    const manifest = '''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:2
#EXT-X-KEY:METHOD=AES-128,URI="a.key",IV=0x00000000000000000000000000000001
#EXT-X-MAP:URI="a.mp4"
#EXTINF:2,
one.m4s
#EXT-X-DISCONTINUITY
#EXT-X-KEY:METHOD=AES-128,URI="b.key",IV=0x00000000000000000000000000000002
#EXT-X-MAP:URI="b.mp4"
#EXTINF:2,
two.m4s
#EXT-X-ENDLIST
''';
    final data = {
      '/a.key': List.filled(16, 1),
      '/b.key': List.filled(16, 2),
      '/a.mp4': [3],
      '/b.mp4': [4],
      '/one.m4s': [5],
      '/two.m4s': [6],
    };
    server.listen((request) async {
      if (request.uri.path == '/index.m3u8') {
        request.response.write(manifest);
      } else {
        request.response.add(data[request.uri.path]!);
      }
      await request.response.close();
    });

    await downloadPlaylist();
    final playlist = artifact('index.m3u8');
    final body = await playlist.readAsString();
    final keys = RegExp(r'URI="(key_[^"]+)"').allMatches(body);
    final maps = RegExp(r'URI="(init_[^"]+)"').allMatches(body);
    expect(keys.map((match) => match.group(1)).toSet(), hasLength(2));
    expect(maps.map((match) => match.group(1)).toSet(), hasLength(2));
    expect(
      await artifact(keys.first.group(1)!).readAsBytes(),
      List.filled(16, 1),
    );
    expect(await artifact(maps.first.group(1)!).readAsBytes(), [3]);
    expect(await isOfflineMediaIntact(playlist.path), isTrue);
    await artifact(maps.first.group(1)!).delete();
    expect(await isOfflineMediaIntact(playlist.path), isFalse);
  });

  test(
    'HLS implicit ranges become local files containing exact bytes',
    () async {
      final requested = <String>[];
      server.listen((request) async {
        if (request.uri.path == '/index.m3u8') {
          request.response.write('''
#EXTM3U
#EXT-X-VERSION:4
#EXT-X-TARGETDURATION:2
#EXTINF:2,
#EXT-X-BYTERANGE:4@0
data.ts
#EXTINF:2,
#EXT-X-BYTERANGE:4
data.ts
#EXT-X-ENDLIST
''');
        } else {
          final range = request.headers.value(HttpHeaders.rangeHeader)!;
          requested.add(range);
          final start = range == 'bytes=0-3' ? 0 : 4;
          request.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${start + 3}/8',
            )
            ..add(List.generate(4, (index) => index + start));
        }
        await request.response.close();
      });

      await downloadPlaylist();
      expect(requested, unorderedEquals(['bytes=0-3', 'bytes=4-7']));
      expect(await artifact('seg_00001.ts').readAsBytes(), [0, 1, 2, 3]);
      expect(await artifact('seg_00002.ts').readAsBytes(), [4, 5, 6, 7]);
      expect(
        await artifact('index.m3u8').readAsString(),
        isNot(contains('BYTERANGE')),
      );
    },
  );

  test('empty VOD playlists cannot be finalized', () async {
    server.listen((request) async {
      request.response.write(
        '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-ENDLIST\n',
      );
      await request.response.close();
    });
    await expectLater(
      downloadPlaylist(),
      throwsA(isA<DownloadUnsupportedException>()),
    );
    expect(await artifact('index.m3u8').exists(), isFalse);
  });

  test(
    'resumed direct file is published only after all bytes arrive',
    () async {
      final content = <int>[
        0,
        0,
        0,
        9,
        109,
        111,
        111,
        118,
        1,
        0,
        0,
        0,
        9,
        109,
        100,
        97,
        116,
        2,
      ];
      await artifact('video.mp4.part').writeAsBytes(content.sublist(0, 4));
      await artifact('video.mp4.part.validator').writeAsString('"same-object"');
      final requested = <String?>[];
      server.listen((request) async {
        requested.add(request.headers.value(HttpHeaders.rangeHeader));
        final start = requested.length == 1 ? 4 : 6;
        final end = requested.length == 1 ? 5 : content.length - 1;
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${content.length}',
          )
          ..headers.set(HttpHeaders.etagHeader, '"same-object"')
          ..add(content.sublist(start, end + 1));
        await request.response.close();
      });

      Future<void> attempt() => engine.downloadFile(
        url: '$origin/video.mp4',
        headers: const {},
        dirPath: output.path,
        fileName: 'video.mp4',
        cancelToken: CancelToken(),
      );

      await expectLater(
        attempt(),
        throwsA(isA<DownloadUnsupportedException>()),
      );
      expect(await artifact('video.mp4').exists(), isFalse);
      await attempt();
      expect(requested, ['bytes=4-', 'bytes=6-']);
      expect(await artifact('video.mp4').readAsBytes(), content);
    },
  );
}
