import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/engine/local_hls_proxy.dart';
import 'package:xml/xml.dart';

void main() {
  late HttpServer site;
  late Uri base;
  late HttpClient client;
  late LocalHlsProxy proxy;
  final longPart = 'x' * 5200;
  setUp(() async {
    site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${site.port}/');
    proxy = LocalHlsProxy();
    client = HttpClient();
    await proxy.start();
  });
  tearDown(() async {
    client.close(force: true);
    await proxy.stop();
    await site.close(force: true);
  });
  Future<String> read(Uri uri, {int status = 200, String? range}) async {
    final request = await client.getUrl(uri);
    if (range != null) request.headers.set('Range', range);
    final response = await request.close();
    expect(response.statusCode, status);
    return response.transform(utf8.decoder).join();
  }

  test(
    'a refused root playlist is reported once, a child can fail independently',
    () async {
      var denied = 0;
      final calls = <String>[];
      site.listen((request) async {
        calls.add(request.uri.path);
        if (request.uri.path == '/index.m3u8') {
          request.response.write(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000\nvariant.m3u8\n',
          );
        } else {
          request.response.statusCode = request.uri.path == '/variant.m3u8'
              ? 401
              : 403;
        }
        await request.response.close();
      });
      await proxy.stop();
      await proxy.start(onSegmentAccessDenied: () => denied++);
      final index = Uri.parse(proxy.playlistUrl(base.resolve('index.m3u8')));
      final variant = Uri.parse((await read(index)).trim().split('\n').last);
      await read(variant, status: 401);
      expect(denied, 0);
      final root = Uri.parse(proxy.playlistUrl(base.resolve('expired.m3u8')));
      await read(root, status: 403);
      await read(root, status: 403);
      expect(denied, 1);
      expect(calls, ['/index.m3u8', '/variant.m3u8', '/expired.m3u8']);
    },
  );

  test('segment denials stop a playback session before a false end', () async {
    var denied = 0;
    var hits = 0;
    site.listen((request) async {
      final path = request.uri.path;
      if (path == '/list.m3u8') {
        request.response.write(
          '#EXTM3U\n#EXT-X-TARGETDURATION:5\n'
          '#EXTINF:5,\ngood.ts\n#EXTINF:5,\nbad.ts\n'
          '#EXTINF:5,\ntext.vtt\n#EXT-X-ENDLIST\n',
        );
      } else {
        hits++;
        if (path != '/good.ts') request.response.statusCode = 403;
      }
      await request.response.close();
    });
    Future<List<Uri>> segments() async {
      final url = Uri.parse(proxy.playlistUrl(base.resolve('list.m3u8')));
      final text = await read(url);
      return const LineSplitter()
          .convert(text)
          .where((line) => line.startsWith('http'))
          .map(Uri.parse)
          .toList();
    }

    await proxy.stop();
    await proxy.start(onSegmentAccessDenied: () => denied++);
    final urls = await segments();
    for (var i = 0; i < 3; i++) {
      await read(urls[2], status: 403);
    }
    await read(urls[1], status: 403);
    await read(urls[1], status: 403);
    await read(urls[0]);
    await read(urls[1], status: 403);
    await read(urls[1], status: 403);
    expect(denied, 0);
    await read(urls[1], status: 403);
    expect(denied, 1);
    expect(proxy.segmentAccessDenied, isTrue);
    final before = hits;
    await read(urls[1], status: 403);
    expect(hits, before);
    expect(denied, 1);
    await proxy.stop();
    await proxy.start();
    final fresh = await segments();
    for (var i = 0; i < 4; i++) {
      await read(fresh[1], status: 403);
    }
    await read(fresh[0]);
    expect(hits, before + 5);
    expect(proxy.segmentAccessDenied, isFalse);
    expect(denied, 1);
  });

  test(
    'long nested HLS paths, init and byte ranges use private short URLs',
    () async {
      final hits = <String>[];
      site.listen((request) async {
        final path = request.uri.path;
        hits.add(path);
        final reply = request.response;
        expect(request.headers.value('X-Session'), 'private');
        expect(path.startsWith('/$longPart/'), isTrue);
        switch (path.split('/').last) {
          case 'index.m3u8':
            reply.write(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000\nmedia.m3u8\n',
            );
          case 'media.m3u8':
            reply.add(
              utf8.encode(
                '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,Звук\nseg.m4s?sig=a%2Bb%26c\n#EXT-X-ENDLIST\n',
              ),
            );
          case 'init.mp4':
            reply.write('init');
          case 'seg.m4s':
            expect(request.uri.queryParameters['sig'], 'a+b&c');
            expect(request.headers.value('range'), 'bytes=1-2');
            reply
              ..statusCode = 206
              ..headers.set('Content-Range', 'bytes 1-2/4')
              ..write('ab');
          default:
            reply.statusCode = 404;
        }
        await reply.close();
      });
      final url = Uri.parse(
        proxy.playlistUrl(
          base.resolve('$longPart/index.m3u8'),
          headers: {'X-Session': 'private'},
        ),
      );
      final master = await read(url);
      final child = Uri.parse(LineSplitter.split(master).last);
      final playlist = await read(child);
      expect(playlist, contains('Звук'));
      final init = Uri.parse(RegExp('URI="([^"]+)"').firstMatch(playlist)![1]!);
      final segment = Uri.parse(
        LineSplitter.split(playlist).firstWhere((s) => s.startsWith('http:')),
      );
      for (final u in [url, child, init, segment]) {
        expect(u.toString().length, lessThan(128));
        expect(u.toString(), isNot(contains('private')));
      }
      expect(await read(init), 'init');
      expect(await read(segment, range: 'bytes=1-2', status: 206), 'ab');
      expect(hits.length, 4);
      await proxy.stop();
      await proxy.start();
      final newUrl = Uri.parse(proxy.mediaUrl(base.resolve('sample.mp4')));
      await read(segment.replace(port: newUrl.port), status: 404);
      await read(
        newUrl.replace(queryParameters: {'u': base.toString()}),
        status: 404,
      );
      expect(hits.length, 4);
    },
  );
  test(
    'live refreshes reuse children and keep credentials at their origin',
    () async {
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      site.listen((req) async {
        expect(req.headers.value('Cookie'), 'id=sample');
        expect(req.headers.value('Authorization'), 'Bearer test');
        req.response.write(
          '#EXTM3U\n#EXTINF:4,\nhttp://127.0.0.1:${cdn.port}/part.ts\n',
        );
        await req.response.close();
      });
      cdn.listen((req) async {
        expect(req.headers.value('Cookie'), isNull);
        expect(req.headers.value('Authorization'), isNull);
        expect(req.headers.value('X-Session'), 'demo');
        req.response.write('ok');
        await req.response.close();
      });
      final url = Uri.parse(
        proxy.playlistUrl(
          base.resolve('/live.m3u8'),
          headers: {
            'Cookie': 'id=sample',
            'Authorization': 'Bearer test',
            'X-Session': 'demo',
          },
        ),
      );
      final first = await read(url);
      expect(await read(url), first);
      final part = await client.getUrl(
        Uri.parse(LineSplitter.split(first).last),
      );
      part.headers.set('Cookie', 'id=sample');
      expect(await (await part.close()).transform(utf8.decoder).join(), 'ok');
    },
  );
  test('redirects rebase child paths without forwarding credentials', () async {
    final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => cdn.close(force: true));
    site.listen((request) async {
      expect(request.headers.value('Authorization'), 'Bearer test');
      request.response
        ..statusCode = 302
        ..headers.set(
          'location',
          'http://127.0.0.1:${cdn.port}/live/${request.uri.pathSegments.last}',
        );
      await request.response.close();
    });
    cdn.listen((request) async {
      expect(request.headers.value('Authorization'), isNull);
      expect(request.headers.value('Cookie'), isNull);
      expect(request.headers.value('Proxy-Authorization'), isNull);
      expect(request.headers.value('X-Session'), 'demo');
      expect(request.uri.path.startsWith('/live/'), isTrue);
      if (request.uri.path.endsWith('.m3u8')) {
        request.response.write('#EXTM3U\n#EXTINF:4,\nclip.ts\n');
      } else {
        expect(request.headers.value('range'), 'bytes=0-');
        request.response.write('ok');
      }
      await request.response.close();
    });
    const headers = {
      'Cookie': 'id=sample',
      'Authorization': 'Bearer test',
      'Proxy-Authorization': 'Basic demo',
      'X-Session': 'demo',
    };
    final master = Uri.parse(
      proxy.playlistUrl(base.resolve('/stream.m3u8'), headers: headers),
    );
    final playlist = await read(master);
    expect(
      await read(
        Uri.parse(LineSplitter.split(playlist).last),
        range: 'bytes=0-',
      ),
      'ok',
    );
    final file = Uri.parse(
      proxy.mediaUrl(base.resolve('/file.mp4'), headers: headers),
    );
    expect(await read(file, range: 'bytes=0-'), 'ok');
  });
  test(
    'same URL with concurrent sessions keeps each header snapshot',
    () async {
      site.listen((req) async {
        final label = req.headers.value('X-Session')!;
        if (req.uri.path == '/entry.m3u8') {
          if (label == 'first') {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          req.response.write('#EXTM3U\n#EXTINF:4,\nclip.ts\n');
        } else {
          req.response.write(label);
        }
        await req.response.close();
      });
      Future<String> session(String id) async {
        final headers = {'X-Session': id};
        final url = Uri.parse(
          proxy.playlistUrl(base.resolve('entry.m3u8'), headers: headers),
        );
        headers.clear();
        final text = await read(url);
        return read(Uri.parse(LineSplitter.split(text).last));
      }

      expect(await Future.wait([session('first'), session('second')]), [
        'first',
        'second',
      ]);
    },
  );
  test(
    'DASH inherits relative bases and expands templates with UTF-8 labels',
    () async {
      site.listen((req) async {
        if (req.uri.path.endsWith('.mpd')) {
          req.response.add(
            utf8.encode('''<MPD><BaseURL>../$longPart/</BaseURL>
        <Period><BaseURL>files/</BaseURL><AdaptationSet><Label>Русский</Label>
        <SegmentTemplate media="\$RepresentationID\$/seg-\$Number%05d\$.m4s?part=1&amp;f=2" />
        <Representation id="hd"><BaseURL>video/</BaseURL>
        </Representation></AdaptationSet></Period></MPD>'''),
          );
        } else {
          expect(
            req.uri,
            Uri.parse('/$longPart/files/video/hd/seg-00003.m4s?part=1&f=2'),
          );
          req.response.write('part');
        }
        await req.response.close();
      });
      final xml = await read(
        Uri.parse(proxy.dashUrl(base.resolve('start/entry.mpd'))),
      );
      expect(xml, contains('Русский'));
      final link = XmlDocument.parse(xml)
          .findAllElements('Representation')
          .single
          .findElements('SegmentTemplate')
          .single
          .getAttribute('media')!;
      expect(link.length, lessThan(150));
      final expanded = link
          .replaceAll(r'$RepresentationID$', 'hd')
          .replaceAll(r'$Number%05d$', '00003');
      expect(await read(Uri.parse(expanded)), 'part');
      await read(
        Uri.parse(expanded.replaceFirst('v0=hd', 'v0=..')),
        status: 404,
      );
    },
  );
}
