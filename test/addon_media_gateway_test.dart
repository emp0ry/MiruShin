import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/application/library_addon_identity.dart';
import 'package:mirushin/features/addons/data/addon_media_session.dart';
import 'package:mirushin/features/addons/protocol/addon_media.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/addons/protocol/guarded_hls.dart';
import 'package:mirushin/features/addons/protocol/torrent_source.dart';
import 'package:mirushin/shared/models/media_item.dart';
import 'package:pointycastle/export.dart';

void main() {
  test(
    'managed video probe checks EBML DocType and relays actual media type',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      var bytes = <int>[];
      server.listen((r) async {
        r.response.contentLength = bytes.length;
        if (r.headers.value('range') != null) {
          r.response.statusCode = 206;
          r.response.headers.set(
            'Content-Range',
            'bytes 0-${bytes.length - 1}/${bytes.length}',
          );
        }
        r.response.add(bytes);
        await r.response.close();
      });
      final url = Uri.parse('http://127.0.0.1:${server.port}/test.media');
      final access = AddonMediaAccess(
        url: url,
        addonOrigin: url.origin,
        allowLocal: true,
        isTorrent: true,
        managedTorrent: true,
      );
      for (final (doc, ext, type) in [
        ('matroska', 'mkv', 'video/x-matroska'),
        ('webm', 'webm', 'video/webm'),
      ]) {
        bytes = [
          0x1a,
          0x45,
          0xdf,
          0xa3,
          0x80 + doc.length + 3,
          0x42,
          0x82,
          0x80 + doc.length,
          ...ascii.encode(doc),
          ...List.filled(380, 0),
        ];
        final session = await access.open();
        expect(session.uri.path, endsWith('.$ext'));
        final r = await (await client.getUrl(session.uri)).close();
        expect(r.headers.contentType?.mimeType, type);
        expect(await r.fold(<int>[], (List<int> a, b) => a..addAll(b)), bytes);
        await session.close();
      }
      bytes[7] = 255;
      await expectLater(access.open(), throwsA(TorrentFailure.file));
      bytes = [0x1a, 0x45, 0xdf, 0xa3, 0x80, ...ascii.encode('matroska')];
      await expectLater(access.open(), throwsA(TorrentFailure.file));
    },
  );

  test(
    'managed range observes aggregate telemetry only until failure',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var polls = 0;
      HttpResponse? media;
      server.listen((request) async {
        if (request.uri.path.endsWith('/status')) {
          polls++;
          request.response.write(
            jsonEncode({
              'peers': 3,
              'bytesPerSecond': 4096,
              'metadata': polls > 1,
              'ready': polls > 1,
            }),
          );
          await request.response.close();
          if (polls == 2) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
            media!.statusCode = 503;
            media!.headers.set('x-mirushin-failure', 'metadata-timeout');
            await media!.close();
          }
        } else {
          media = request.response;
        }
      });
      final url = Uri.parse('http://127.0.0.1:${server.port}/fixture.mp4');
      final access = AddonMediaAccess(
        url: url,
        addonOrigin: url.origin,
        allowLocal: true,
        isTorrent: true,
        managedTorrent: true,
      );
      final samples = <TorrentProgress>[];
      await expectLater(
        access.open(onProgress: samples.add),
        throwsA(TorrentFailure.metadata),
      );
      expect(samples.map((p) => p.stage), [
        'Waiting for metadata…',
        'Waiting for media pieces…',
      ]);
      expect(samples.last.bytesPerSecond, 4096);
      expect(samples.last.peers, 3);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(polls, 2);
    },
  );
  test(
    'companion reports typed failures without reflecting untrusted headers',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final cases = {
        'busy': TorrentFailure.busy,
        'trackers': TorrentFailure.trackers,
        'metadata-limit': TorrentFailure.metadataLimit,
        'metadata-invalid': TorrentFailure.invalidMetadata,
        'engine': TorrentFailure.unavailable,
        'untrusted-message': TorrentFailure.unavailable,
      };
      var reason = '';
      server.listen((request) async {
        request.response.statusCode = 503;
        request.response.headers.set('x-mirushin-failure', reason);
        await request.response.close();
      });
      final url = Uri.parse('http://127.0.0.1:${server.port}/fixture.media');
      final access = AddonMediaAccess(
        url: url,
        addonOrigin: url.origin,
        allowLocal: true,
        managedTorrent: true,
        isTorrent: true,
      );
      for (final entry in cases.entries) {
        reason = entry.key;
        await expectLater(access.open(), throwsA(entry.value));
      }
    },
  );

  test(
    'companion timeout and invalid file fail before a decoder is tried',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var hits = 0;
      server.listen((request) async {
        hits++;
        expect(request.headers.value('range'), 'bytes=0-4095');
        request.response.statusCode = hits == 2 ? 404 : 503;
        request.response.headers.set(
          'x-mirushin-failure',
          hits == 3 ? 'no-peers' : 'metadata-timeout',
        );
        await request.response.close();
      });
      final url = Uri.parse('http://127.0.0.1:${server.port}/fixture.mp4');
      final access = AddonMediaAccess(
        url: url,
        addonOrigin: url.origin,
        allowLocal: true,
        isTorrent: true,
      );
      await expectLater(access.open(), throwsA(TorrentFailure.metadata));
      await expectLater(access.open(), throwsA(TorrentFailure.file));
      await expectLater(access.open(), throwsA(TorrentFailure.noPeers));
      expect(hits, 3);
    },
  );

  test(
    'native gateway guards redirects, nested HLS, keys and clear ranges',
    () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      final blocked = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => blocked.close(force: true));
      var blockedHits = 0;
      blocked.listen((request) async {
        blockedHits++;
        await request.response.close();
      });
      final origin = 'http://127.0.0.1:${upstream.port}';
      final crossOrigin = 'http://127.0.0.1:${blocked.port}';
      final key = Uint8List.fromList(List.generate(16, (index) => index));
      final clear = Uint8List.fromList(
        List.generate(564, (index) => index % 188 == 0 ? 0x47 : 0),
      );
      final iv = Uint8List(16)..last = 7;
      final encrypt =
          PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
            ..init(
              true,
              PaddedBlockCipherParameters(
                ParametersWithIV(KeyParameter(key), iv),
                null,
              ),
            );
      final encrypted = encrypt.process(clear);
      final requests = <String, String?>{};
      upstream.listen((request) async {
        final response = request.response;
        expect(request.headers.value('Authorization'), isNull);
        requests[request.uri.path] = request.headers.value('User-Agent');
        switch (request.uri.path) {
          case '/master.m3u8':
            response.write(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=12000\n/variant.m3u8\n',
            );
          case '/variant.m3u8':
            response.write(
              '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:7\n'
              '#EXT-X-KEY:METHOD=AES-128,URI="/redirect-key"\n'
              '#EXTINF:2,\n/segment.ts\n#EXT-X-ENDLIST\n',
            );
          case '/redirect-key':
            response.statusCode = 302;
            response.headers.set(HttpHeaders.locationHeader, '/key');
          case '/key':
            response.add(key);
          case '/segment.ts':
            response.add(encrypted);
          case '/cross.mp4':
            response.statusCode = 302;
            response.headers.set(
              HttpHeaders.locationHeader,
              '$crossOrigin/other.mp4',
            );
          case '/fake.mp4':
            response.headers.contentType = ContentType('video', 'mp4');
            response.write('This is not a media container or a safe playlist.');
          case '/bad-key.m3u8':
            response.write(
              '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="$crossOrigin/key"\n'
              '#EXTINF:2,\n/segment.ts\n',
            );
        }
        await response.close();
      });
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<(int, Uint8List)> get(Uri url, {String? range}) async {
        final request = await client.getUrl(url);
        if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
        final response = await request.close();
        final buffer = BytesBuilder();
        await response.forEach(buffer.add);
        return (response.statusCode, buffer.takeBytes());
      }

      Future<AddonMediaSession> open(String path) async {
        final session = await AddonMediaAccess(
          url: Uri.parse('$origin/$path'),
          addonOrigin: origin,
          allowLocal: true,
          headers: const {
            'User-Agent': 'fixture-only',
            'Authorization': 'must-not-be-forwarded',
          },
        ).open();
        addTearDown(session.close);
        return session;
      }

      final session = await open('master.m3u8');
      Uri child(Uint8List bytes) => Uri.parse(
        utf8
            .decode(bytes)
            .split('\n')
            .singleWhere((line) => line.startsWith('http:')),
      );
      final (masterStatus, master) = await get(session.uri, range: 'bytes=0-');
      expect(masterStatus, 200);
      final (variantStatus, variant) = await get(child(master));
      expect(variantStatus, 200);
      expect(utf8.decode(variant), isNot(contains('EXT-X-KEY')));
      expect(utf8.decode(variant), isNot(contains(origin)));
      final (rangeStatus, bytes) = await get(
        child(variant),
        range: 'bytes=0-200',
      );
      expect(rangeStatus, 206);
      expect(bytes, clear.sublist(0, 201));
      expect(requests['/key'], 'fixture-only');
      expect((await get((await open('cross.mp4')).uri)).$1, 502);
      expect((await get((await open('fake.mp4')).uri)).$1, 502);
      final badKey = await get((await open('bad-key.m3u8')).uri);
      expect((await get(child(badKey.$2))).$1, 502);
      expect(blockedHits, 0);
      expect((await get(session.uri.resolve('/forged.mp4'))).$1, 404);
    },
  );

  test('HLS rejects unsupported fetch-bearing extensions', () {
    final base = Uri.parse('https://fixture.invalid/master.m3u8');
    for (final tag in [
      '#EXT-X-DEFINE:NAME="x",VALUE="a"',
      '#EXT-X-CONTENT-STEERING:SERVER-URI="/steer"',
      '#EXT-X-PART:DURATION=1,URI="/segment"',
      '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="/key"',
    ]) {
      expect(
        () => rewriteGuardedHls(
          '#EXTM3U\n$tag\n',
          base,
          (uri, kind, {cipher}) => '/local',
        ),
        throwsA(isA<AddonException>()),
      );
    }
  });

  test('torrent identities normalize and detect conflicts', () {
    const hash = '0000000000000000000000000000000000000000';
    const magnet =
        'magnet:?xt=urn:btih:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&tr=http://fixture.invalid';
    final source = TorrentSource.parse(hash: hash, url: magnet, fileIndex: 2)!;
    expect(source.infoHash, hash);
    final companion = TorrentCompanion(
      'http://127.0.0.1:1234/abcdefghijklmnopqrstuvwx/',
    );
    expect(companion.mediaUrl(source).pathSegments.last, '2.mp4');
    expect(companion.mediaUrl(source).hasQuery, isFalse);
    expect(
      TorrentSource.parse(hash: '1${hash.substring(1)}', url: magnet),
      isNull,
    );
    expect(TorrentSource.parse(hash: hash, fileIndex: -1), isNull);
    expect(AddonStream({'infoHash': hash, 'fileIdx': '2'}).torrent, isNull);
    expect(
      () =>
          TorrentCompanion('https://fixture.invalid/abcdefghijklmnopqrstuvwx/'),
      throwsA(isA<AddonException>()),
    );
  });

  test(
    'verified TV specials and anime entries use distinct episode namespaces',
    () {
      final series = MediaItem.fromJson({
        'id': 'tmdb:tv:421',
        'title': 'Fixture TV',
        'type': 'series',
      });
      final anime = MediaItem.fromJson({
        'id': 'anilist:11',
        'title': 'Fixture Cour 2',
        'type': 'anime',
      });
      expect(
        LibraryAddonIdentity(series, {
          'imdb': 'tt123',
          'tmdb': '421',
        }).videoIds(0, 4),
        ['tt123:0:4', 'tmdb:421:0:4'],
      );
      expect(
        LibraryAddonIdentity(anime, {
          'imdb': 'tt123',
          'anilist': '11',
          'mal': '22',
        }).videoIds(1, 3),
        ['anilist:11:3', 'mal:22:3'],
      );
      expect(
        LibraryAddonIdentity(anime, {'imdb': 'tt123'}).videoIds(1, 3),
        isEmpty,
      );
    },
  );
}
