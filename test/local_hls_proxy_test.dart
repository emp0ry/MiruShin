import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/engine/local_hls_proxy.dart';

void main() {
  test(
    'local manifest reads reject an oversized file without decoding it',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'mirushin_manifest_limit_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/index.m3u8');
      await file.writeAsBytes(Uint8List(4 * 1024 * 1024 + 1));
      final proxy = LocalHlsProxy();
      addTearDown(proxy.stop);
      await proxy.start();
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(
        Uri.parse(proxy.playlistUrl(file.uri)),
      );
      final response = await request.close();
      expect(response.statusCode, HttpStatus.badGateway);
      await response.drain<void>();
    },
  );

  test('a one-use direct media URL is fetched only once', () async {
    final Uint8List video = Uint8List.fromList(<int>[
      0,
      0,
      0,
      24,
      0x66,
      0x74,
      0x79,
      0x70,
      ...List<int>.filled(128, 0x41),
    ]);
    int upstreamRequests = 0;
    final HttpServer upstream = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final StreamSubscription<HttpRequest> subscription = upstream.listen((
      HttpRequest request,
    ) {
      upstreamRequests++;
      if (upstreamRequests == 1) {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.binary
          ..add(video);
      } else {
        request.response.statusCode = HttpStatus.forbidden;
      }
      unawaited(request.response.close());
    });
    final LocalHlsProxy proxy = LocalHlsProxy();
    final HttpClient client = HttpClient();
    try {
      await proxy.start();
      final Uri source = Uri.parse(
        'http://127.0.0.1:${upstream.port}/one-use-media',
      );
      final HttpClientResponse response = await (await client.getUrl(
        Uri.parse(proxy.playlistUrl(source)),
      )).close();
      expect(response.statusCode, HttpStatus.ok);
      expect(
        await response.fold<List<int>>(<int>[], (a, b) => a..addAll(b)),
        video,
      );
      expect(upstreamRequests, 1);
    } finally {
      client.close(force: true);
      await proxy.stop();
      await subscription.cancel();
      await upstream.close(force: true);
    }
  });

  test('mislabelled HLS URL streams MP4 bytes and preserves Range', () async {
    final Uint8List video = Uint8List.fromList(<int>[
      0,
      0,
      0,
      24,
      0x66,
      0x74,
      0x79,
      0x70,
      ...List<int>.filled(128, 0x41),
    ]);
    final HttpServer upstream = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final StreamSubscription<HttpRequest> subscription = upstream.listen((
      HttpRequest request,
    ) {
      final bool ranged =
          request.headers.value(HttpHeaders.rangeHeader) != null;
      // Some CDNs send opaque media as application/octet-stream.
      request.response.headers.contentType = ContentType.binary;
      if (ranged) {
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-7/${video.length}',
          )
          ..add(video.sublist(0, 8));
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(video);
      }
      unawaited(request.response.close());
    });
    final LocalHlsProxy proxy = LocalHlsProxy();
    final HttpClient client = HttpClient();
    try {
      await proxy.start();
      final Uri source = Uri.parse(
        'http://127.0.0.1:${upstream.port}/opaque-stream',
      );
      final Uri local = Uri.parse(proxy.playlistUrl(source));
      final HttpClientResponse first = await (await client.getUrl(
        local,
      )).close();
      expect(first.statusCode, HttpStatus.ok);
      expect(first.headers.contentType?.mimeType, 'application/octet-stream');
      expect(
        await first.fold<List<int>>(<int>[], (a, b) => a..addAll(b)),
        video,
      );

      final HttpClientRequest rangeRequest = await client.getUrl(local);
      rangeRequest.headers.set(HttpHeaders.rangeHeader, 'bytes=0-7');
      final HttpClientResponse partial = await rangeRequest.close();
      expect(partial.statusCode, HttpStatus.partialContent);
      expect(
        partial.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 0-7/${video.length}',
      );
      expect(
        await partial.fold<List<int>>(<int>[], (a, b) => a..addAll(b)),
        video.sublist(0, 8),
      );
    } finally {
      client.close(force: true);
      await proxy.stop();
      await subscription.cancel();
      await upstream.close(force: true);
    }
  });

  test('HTML masquerading as a playlist is not treated as video', () async {
    final HttpServer upstream = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final StreamSubscription<HttpRequest> subscription = upstream.listen((
      HttpRequest request,
    ) {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.html
        ..write('<html>Not a video</html>');
      unawaited(request.response.close());
    });
    final LocalHlsProxy proxy = LocalHlsProxy();
    final HttpClient client = HttpClient();
    try {
      await proxy.start();
      final Uri source = Uri.parse('http://127.0.0.1:${upstream.port}/opaque');
      final HttpClientResponse response = await (await client.getUrl(
        Uri.parse(proxy.playlistUrl(source)),
      )).close();
      expect(response.statusCode, HttpStatus.badGateway);
      await response.drain<void>();
    } finally {
      client.close(force: true);
      await proxy.stop();
      await subscription.cancel();
      await upstream.close(force: true);
    }
  });

  test('a failed signed edge retries the same URL through DNS', () async {
    final HttpServer upstream = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final StreamSubscription<HttpRequest> subscription = upstream.listen((
      HttpRequest request,
    ) {
      request.response
        ..statusCode = HttpStatus.ok
        ..write('#EXTM3U\n#EXT-X-ENDLIST\n');
      unawaited(request.response.close());
    });
    final LocalHlsProxy proxy = LocalHlsProxy();
    final HttpClient client = HttpClient();
    try {
      await proxy.start();
      // 127.0.0.2 has no listener; the hostname 127.0.0.1 does. The signed
      // query must be retained while only the socket destination changes.
      final Uri source = Uri.parse(
        'http://127.0.0.1:${upstream.port}/index.m3u8?urls=127.0.0.2&sig=test',
      );
      final Uri local = Uri.parse(proxy.playlistUrl(source));
      final HttpClientResponse response = await (await client.getUrl(
        local,
      )).close();
      expect(response.statusCode, HttpStatus.ok);
      expect(
        await response.transform(utf8.decoder).join(),
        contains('#EXTM3U'),
      );
    } finally {
      client.close(force: true);
      await proxy.stop();
      await subscription.cancel();
      await upstream.close(force: true);
    }
  });

  test(
    'rewritten playlist and segment URLs preserve provider headers',
    () async {
      final HttpServer upstream = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      late final String upstreamOrigin;
      final List<
        ({String path, String? referer, String? origin, String? acceptEncoding})
      >
      seen =
          <
            ({
              String path,
              String? referer,
              String? origin,
              String? acceptEncoding,
            })
          >[];

      upstreamOrigin = 'http://${upstream.address.address}:${upstream.port}';
      final StreamSubscription<HttpRequest> upstreamSub = upstream.listen((
        HttpRequest request,
      ) {
        seen.add((
          path: request.uri.path,
          referer: request.headers.value(HttpHeaders.refererHeader),
          origin: request.headers.value('origin'),
          acceptEncoding: request.headers.value(
            HttpHeaders.acceptEncodingHeader,
          ),
        ));

        switch (request.uri.path) {
          case '/master.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType(
                'application',
                'vnd.apple.mpegurl',
              )
              ..write(
                '#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1000\n'
                '$upstreamOrigin/media.m3u8\n',
              );
          case '/media.m3u8':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType(
                'application',
                'vnd.apple.mpegurl',
              )
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:4\n'
                '#EXTINF:4,\n'
                '$upstreamOrigin/segment.ts\n'
                '#EXT-X-ENDLIST\n',
              );
          case '/segment.ts':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.binary
              ..write('segment');
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        unawaited(request.response.close());
      });

      final LocalHlsProxy proxy = LocalHlsProxy();
      final HttpClient client = HttpClient();

      Future<String> read(Uri uri, {Map<String, String>? headers}) async {
        final HttpClientRequest request = await client.getUrl(uri);
        headers?.forEach(request.headers.set);
        final HttpClientResponse response = await request.close();
        expect(response.statusCode, HttpStatus.ok);
        return response.transform(utf8.decoder).join();
      }

      try {
        await proxy.start();
        final Uri masterUri = Uri.parse('$upstreamOrigin/master.m3u8');
        final Uri proxiedMaster = Uri.parse(
          proxy.playlistUrl(
            masterUri,
            headers: const <String, String>{
              'Referer': 'https://provider.example/watch',
              'Origin': 'https://provider.example',
            },
          ),
        );

        final String master = await read(proxiedMaster);
        final Uri proxiedMedia = Uri.parse(
          const LineSplitter()
              .convert(master)
              .firstWhere((String line) => line.startsWith('http://127.0.0.1')),
        );
        expect(proxiedMedia.queryParameters['h'], isNotNull);

        final String media = await read(
          proxiedMedia,
          headers: const <String, String>{
            'Referer': 'http://127.0.0.1/local-master.m3u8',
            'Origin': 'http://127.0.0.1',
          },
        );
        final Uri proxiedSegment = Uri.parse(
          const LineSplitter()
              .convert(media)
              .firstWhere((String line) => line.startsWith('http://127.0.0.1')),
        );
        expect(proxiedSegment.queryParameters['h'], isNotNull);

        await read(
          proxiedSegment,
          headers: const <String, String>{
            'Referer': 'http://127.0.0.1/local-media.m3u8',
            'Origin': 'http://127.0.0.1',
          },
        );

        final masterRequest = seen.singleWhere(
          (
            ({
              String path,
              String? referer,
              String? origin,
              String? acceptEncoding,
            })
            request,
          ) => request.path == '/master.m3u8',
        );
        final mediaRequest = seen.singleWhere(
          (
            ({
              String path,
              String? referer,
              String? origin,
              String? acceptEncoding,
            })
            request,
          ) => request.path == '/media.m3u8',
        );
        final segmentRequest = seen.singleWhere(
          (
            ({
              String path,
              String? referer,
              String? origin,
              String? acceptEncoding,
            })
            request,
          ) => request.path == '/segment.ts',
        );

        expect(masterRequest.acceptEncoding, 'identity');
        expect(mediaRequest.acceptEncoding, 'identity');
        expect(segmentRequest.acceptEncoding, 'identity');
        expect(mediaRequest.referer, 'https://provider.example/watch');
        expect(mediaRequest.origin, 'https://provider.example');
        expect(segmentRequest.referer, 'https://provider.example/watch');
        expect(segmentRequest.origin, 'https://provider.example');
      } finally {
        client.close(force: true);
        await proxy.stop();
        await upstreamSub.cancel();
        await upstream.close(force: true);
      }
    },
  );

  test('serves downloaded HLS as a seekable local HTTP origin', () async {
    final dir = await Directory.systemTemp.createTemp('mirushin_offline_hls_');
    final proxy = LocalHlsProxy();
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await proxy.stop();
      await dir.delete(recursive: true);
    });
    final playlist = File('${dir.path}/index.m3u8');
    final media = File('${dir.path}/video/variant.m3u8');
    const master =
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\n'
        'video/variant.m3u8\n';
    const variant =
        '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:4,\nseg_00001.ts\n#EXT-X-ENDLIST\n';

    await media.parent.create();
    await playlist.writeAsString(master);
    await media.writeAsString(variant);
    await File('${media.parent.path}/key.bin').writeAsBytes([1, 2, 3, 4]);
    await File(
      '${media.parent.path}/seg_00001.ts',
    ).writeAsString('segment-bytes');

    Future<HttpClientResponse> request(
      Uri uri, {
      String? range,
      bool head = false,
    }) async {
      final request = await (head ? client.headUrl(uri) : client.getUrl(uri));
      if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
      return request.close();
    }

    await proxy.start();
    final url = Uri.parse(proxy.playlistUrl(playlist.uri));
    expect(url.pathSegments.last, 'index.m3u8');
    expect(url.hasQuery, isFalse);
    expect(url.toString(), isNot(contains(dir.path)));

    final masterResponse = await request(url);
    expect(masterResponse.statusCode, HttpStatus.ok);
    expect(
      masterResponse.headers.contentType?.mimeType,
      'application/vnd.apple.mpegurl',
    );
    expect(await utf8.decoder.bind(masterResponse).join(), master);

    final variantUrl = url.resolve('video/variant.m3u8');
    final variantResponse = await request(variantUrl);
    expect(variantResponse.statusCode, HttpStatus.ok);
    expect(await utf8.decoder.bind(variantResponse).join(), variant);

    final keyResponse = await request(variantUrl.resolve('key.bin'));
    expect(keyResponse.statusCode, HttpStatus.ok);
    expect(await keyResponse.expand((chunk) => chunk).toList(), [1, 2, 3, 4]);

    final segmentUrl = variantUrl.resolve('seg_00001.ts');
    final segmentResponse = await request(segmentUrl, range: 'bytes=0-6');
    expect(segmentResponse.statusCode, HttpStatus.partialContent);
    expect(segmentResponse.headers.contentType?.mimeType, 'video/mp2t');
    expect(
      segmentResponse.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 0-6/13',
    );
    expect(await utf8.decoder.bind(segmentResponse).join(), 'segment');

    final headResponse = await request(segmentUrl, head: true);
    expect(headResponse.statusCode, HttpStatus.ok);
    expect(headResponse.contentLength, 13);
    expect(headResponse.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
    expect(await headResponse.expand((chunk) => chunk).toList(), isEmpty);

    final unknownPackage = url.replace(
      pathSegments: ['offline', 'unknown', 'index.m3u8'],
    );
    final unknownResponse = await request(unknownPackage);
    expect(unknownResponse.statusCode, HttpStatus.notFound);
    await unknownResponse.drain<void>();

    for (final reference in [
      'https://example.invalid/segment.ts',
      '#EXT-X-KEY:METHOD=AES-128,URI="https://example.invalid/key"\nseg_00001.ts',
      '../outside.ts',
    ]) {
      await media.writeAsString(
        '#EXTM3U\n#EXTINF:4,\n$reference\n#EXT-X-ENDLIST\n',
      );
      final invalidResponse = await request(variantUrl);
      expect(invalidResponse.statusCode, HttpStatus.badGateway);
      await invalidResponse.drain<void>();
    }
  });

  test(
    'remote DASH rewrites relative templates through the media proxy',
    () async {
      final HttpServer upstream = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final String origin =
          'http://${upstream.address.address}:${upstream.port}';
      final List<({String path, String? referer, String? origin})> seen =
          <({String path, String? referer, String? origin})>[];
      final StreamSubscription<HttpRequest> upstreamSub = upstream.listen((
        HttpRequest request,
      ) {
        seen.add((
          path: request.uri.path,
          referer: request.headers.value(HttpHeaders.refererHeader),
          origin: request.headers.value('origin'),
        ));
        switch (request.uri.path) {
          case '/video/stream.mpd':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'dash+xml')
              ..write(
                '<?xml version="1.0"?>'
                '<MPD><Period><AdaptationSet><Representation id="0">'
                '<SegmentTemplate '
                'initialization="init-stream\$RepresentationID\$.m4s" '
                'media="chunk-stream\$RepresentationID\$-'
                '\$Number%05d\$.m4s" />'
                '</Representation></AdaptationSet></Period></MPD>',
              );
          case '/video/init-stream0.m4s':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('video', 'mp4')
              ..write('init');
          case '/video/chunk-stream0-00001.m4s':
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('video', 'mp4')
              ..write('segment');
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        unawaited(request.response.close());
      });

      final LocalHlsProxy proxy = LocalHlsProxy();
      final HttpClient client = HttpClient();

      Future<String> read(Uri uri) async {
        final HttpClientResponse response = await (await client.getUrl(
          uri,
        )).close();
        expect(response.statusCode, HttpStatus.ok);
        return response.transform(utf8.decoder).join();
      }

      try {
        await proxy.start();
        final String manifest = await read(
          Uri.parse(
            proxy.dashUrl(
              Uri.parse('$origin/video/stream.mpd'),
              headers: const <String, String>{
                'Referer': 'https://provider.example/watch',
                'Origin': 'https://provider.example',
              },
            ),
          ),
        );
        final Match initialization = RegExp(
          r'initialization="([^"]+)"',
        ).firstMatch(manifest)!;
        final Match media = RegExp(r'media="([^"]+)"').firstMatch(manifest)!;
        final String initializationUrl = initialization
            .group(1)!
            .replaceAll('&amp;', '&')
            .replaceAll(r'$RepresentationID$', '0');
        final String mediaUrl = media
            .group(1)!
            .replaceAll('&amp;', '&')
            .replaceAll(r'$RepresentationID$', '0')
            .replaceAll(r'$Number%05d$', '00001');

        expect(await read(Uri.parse(initializationUrl)), 'init');
        expect(await read(Uri.parse(mediaUrl)), 'segment');

        final initRequest = seen.singleWhere(
          (request) => request.path == '/video/init-stream0.m4s',
        );
        final segmentRequest = seen.singleWhere(
          (request) => request.path == '/video/chunk-stream0-00001.m4s',
        );
        expect(initRequest.referer, 'https://provider.example/watch');
        expect(initRequest.origin, 'https://provider.example');
        expect(segmentRequest.referer, 'https://provider.example/watch');
        expect(segmentRequest.origin, 'https://provider.example');
      } finally {
        client.close(force: true);
        await proxy.stop();
        await upstreamSub.cancel();
        await upstream.close(force: true);
      }
    },
  );

  test('DASH HLS bridge serves concrete fMP4 tracks with headers', () async {
    final HttpServer upstream = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final String origin = 'http://${upstream.address.address}:${upstream.port}';
    final List<({String path, String? referer})> seen =
        <({String path, String? referer})>[];
    final StreamSubscription<HttpRequest> upstreamSub = upstream.listen((
      HttpRequest request,
    ) {
      seen.add((
        path: request.uri.path,
        referer: request.headers.value(HttpHeaders.refererHeader),
      ));
      if (request.uri.path == '/video/stream.mpd') {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('application', 'dash+xml')
          ..write(r'''<MPD type="static" mediaPresentationDuration="PT4S">
<Period>
  <AdaptationSet contentType="video">
    <Representation id="0" codecs="avc1.4d4028" bandwidth="900000"
        width="1280" height="720">
      <SegmentTemplate timescale="1000"
          initialization="init-stream$RepresentationID$.m4s"
          media="chunk-stream$RepresentationID$-$Number%05d$.m4s">
        <SegmentTimeline><S d="2000" r="1" /></SegmentTimeline>
      </SegmentTemplate>
    </Representation>
  </AdaptationSet>
  <AdaptationSet contentType="audio" lang="ru">
    <Representation id="1" codecs="mp4a.40.2" bandwidth="128000">
      <SegmentTemplate timescale="1000"
          initialization="init-stream$RepresentationID$.m4s"
          media="chunk-stream$RepresentationID$-$Number%05d$.m4s">
        <SegmentTimeline><S d="2000" r="1" /></SegmentTimeline>
      </SegmentTemplate>
    </Representation>
  </AdaptationSet>
</Period>
</MPD>''');
      } else if (request.uri.path.endsWith('.m4s')) {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('video', 'mp4')
          ..write(request.uri.path);
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      unawaited(request.response.close());
    });

    final LocalHlsProxy proxy = LocalHlsProxy();
    final HttpClient client = HttpClient();

    Future<String> read(String url) async {
      final HttpClientResponse response = await (await client.getUrl(
        Uri.parse(url.replaceAll('&amp;', '&')),
      )).close();
      expect(response.statusCode, HttpStatus.ok);
      return response.transform(utf8.decoder).join();
    }

    String mapUrl(String playlist) {
      return RegExp(
        r'#EXT-X-MAP:URI="([^"]+)"',
      ).firstMatch(playlist)!.group(1)!;
    }

    String firstSegmentUrl(String playlist) {
      return const LineSplitter()
          .convert(playlist)
          .firstWhere((String line) => line.startsWith('http://127.0.0.1'));
    }

    String firstRemoteSegmentUrl(String playlist) {
      return const LineSplitter()
          .convert(playlist)
          .firstWhere(
            (String line) =>
                line.startsWith('http://') && line.contains('/video/'),
          );
    }

    try {
      await proxy.start();
      final String masterUrl = await proxy.dashHlsUrl(
        Uri.parse('$origin/video/stream.mpd'),
        headers: const <String, String>{
          'Referer': 'https://provider.example/watch',
        },
      );
      final String master = await read(masterUrl);
      final String audioPlaylistUrl = RegExp(
        r'#EXT-X-MEDIA:[^\n]*URI="([^"]+)"',
      ).firstMatch(master)!.group(1)!;
      final String videoPlaylistUrl = const LineSplitter()
          .convert(master)
          .firstWhere((String line) => line.startsWith('http://127.0.0.1'));

      final String video = await read(videoPlaylistUrl);
      final String audio = await read(audioPlaylistUrl);
      expect(video, contains('#EXT-X-MAP'));
      expect(audio, contains('#EXT-X-MAP'));

      expect(await read(mapUrl(video)), '/video/init-stream0.m4s');
      expect(
        await read(firstSegmentUrl(video)),
        '/video/chunk-stream0-00001.m4s',
      );
      expect(await read(mapUrl(audio)), '/video/init-stream1.m4s');
      expect(
        await read(firstSegmentUrl(audio)),
        '/video/chunk-stream1-00001.m4s',
      );

      final String directMasterUrl = await proxy.dashHlsUrl(
        Uri.parse('$origin/video/stream.mpd'),
        headers: const <String, String>{
          'Referer': 'https://provider.example/watch',
        },
        proxyMedia: false,
      );
      final String directMaster = await read(directMasterUrl);
      final String directVideoPlaylistUrl = const LineSplitter()
          .convert(directMaster)
          .firstWhere((String line) => line.startsWith('http://127.0.0.1'));
      final String directVideo = await read(directVideoPlaylistUrl);
      expect(mapUrl(directVideo), '$origin/video/init-stream0.m4s');
      expect(
        firstRemoteSegmentUrl(directVideo),
        '$origin/video/chunk-stream0-00001.m4s',
      );

      for (final ({String path, String? referer}) request in seen) {
        expect(request.referer, 'https://provider.example/watch');
      }
    } finally {
      client.close(force: true);
      await proxy.stop();
      await upstreamSub.cancel();
      await upstream.close(force: true);
    }
  });
}
