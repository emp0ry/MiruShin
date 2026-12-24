import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/domain/player_models.dart';
import 'package:mirushin/features/player/domain/remote_playback.dart';
import 'package:mirushin/features/player/engine/media_relay.dart';
import 'package:mirushin/features/player/engine/player_engine.dart';
import 'package:mirushin/features/player/engine/relay_playlist.dart';

import 'support/cast_receiver.dart';

void main() {
  const track = SubtitleTrack(id: 'ru', label: 'Русские', url: '');
  const cues = [
    SubtitleCue(
      start: Duration(seconds: 1),
      end: Duration(seconds: 3),
      text: 'Tom & <Jerry>\n\nПривет',
    ),
    SubtitleCue(
      start: Duration(milliseconds: 100),
      end: Duration(milliseconds: 400),
      text: 'Too early',
    ),
  ];

  group('relay', () {
    late FakeVideoSite site;
    late HttpClient tv;

    setUp(() async {
      site = await FakeVideoSite.start();
      tv = HttpClient();
    });
    tearDown(() async {
      tv.close(force: true);
      await site.stop();
    });

    Future<MediaRelay> share(
      String path,
      StreamType type, {
      RemoteSubtitles? subtitles,
    }) async {
      final relay = await MediaRelay.open(
        address: InternetAddress.loopbackIPv4,
        source: PlayerSource(
          url: site.url(path),
          headers: FakeVideoSite.headers,
          streamType: type,
        ),
        hlsSubtitles: subtitles,
      );
      addTearDown(relay.close);
      return relay;
    }

    Future<HttpClientResponse> get(
      Uri url, {
      String method = 'GET',
      String? range,
    }) async {
      final request = await tv.openUrl(method, url);
      if (range != null) request.headers.set('range', range);
      return request.close();
    }

    Future<String> read(Uri url) async => utf8.decodeStream(await get(url));
    List<Uri> links(String playlist) => [
      for (final line in const LineSplitter().convert(playlist))
        if (line.isNotEmpty && !line.startsWith('#')) Uri.parse(line),
    ];

    test('gives a TV a stream that asks for headers', () async {
      final relay = await share('video.m3u8', StreamType.hls);
      expect(relay.media.isHls, isTrue);
      expect(relay.media.live, isFalse);
      expect(relay.media.duration, const Duration(milliseconds: 15500));
      expect(relay.reached, isFalse);

      final playlist = await get(relay.media.url);
      expect(
        playlist.headers.contentType?.mimeType,
        'application/vnd.apple.mpegurl',
      );
      expect(playlist.headers.value('access-control-allow-origin'), '*');
      final text = await utf8.decodeStream(playlist);
      // Neither the site nor its headers leave this device.
      expect(text, isNot(contains('player.example')));
      expect(relay.reached, isTrue);

      final segment = await get(links(text).first);
      expect(segment.headers.contentType?.mimeType, 'video/mp2t');
      // The picture in front of the segment is gone.
      expect(
        await segment.expand((chunk) => chunk).toList(),
        FakeVideoSite.segment,
      );
    });

    test('passes on parts of a file', () async {
      final relay = await share('video.mp4', StreamType.mp4);
      expect(relay.media.contentType, 'video/mp4');
      final part = await get(relay.media.url, range: 'bytes=4-7');
      expect(part.statusCode, 206);
      expect(part.headers.value('content-range'), 'bytes 4-7/12');
      expect(part.headers.contentType?.mimeType, 'video/mp4');
      expect(await utf8.decodeStream(part), 'ftyp');
    });

    test('answers only to the addresses it gave out', () async {
      final relay = await share('video.m3u8', StreamType.hls);
      final url = relay.media.url;
      for (final other in [
        url.replace(path: '/'),
        url.replace(path: '/0.m3u8'),
        url.replace(path: url.path.replaceFirst('0.m3u8', '99.ts')),
        url.replace(
          path: '/m3u8',
          queryParameters: {'u': 'https://example.com/'},
        ),
      ]) {
        final response = await get(other);
        expect(response.statusCode, 404, reason: other.path);
        await response.drain<void>();
      }
      expect(relay.reached, isFalse);
      final written = await get(url, method: 'POST');
      expect(written.statusCode, 405);
    });

    test('adds subtitles to a stream for AirPlay', () async {
      final relay = await share(
        'video.m3u8',
        StreamType.hls,
        subtitles: const RemoteSubtitles(track: track, cues: cues),
      );
      final master = await read(relay.media.url);
      expect(master, contains('#EXT-X-STREAM-INF'));
      expect(master, contains('SUBTITLES="mirushin"'));
      expect(master, contains('NAME="Русские"'));
      final video = await read(links(master).single);
      expect(video, contains('#EXTINF:10'));
      final list = RegExp('URI="([^"]+)"').firstMatch(master)!.group(1)!;
      final text = await read(links(await read(Uri.parse(list))).single);
      // The stream starts at 2 seconds of its own clock.
      expect(text, contains('X-TIMESTAMP-MAP=MPEGTS:180000,'));
      expect(text, contains('Привет'));
    });

    test('tells when the site refuses', () async {
      site.gone = true;
      await expectLater(
        share('video.mp4', StreamType.mp4),
        throwsA(isA<HttpException>()),
      );
    });

    test('goes away with the video', () async {
      final relay = await share('video.mp4', StreamType.mp4);
      await relay.close();
      await expectLater(get(relay.media.url), throwsA(isA<SocketException>()));
    });
  });

  test('playlists point at the relay in every place', () {
    final base = Uri.parse('https://cdn.example/a/master.m3u8');
    final seen = <(String, RelayKind, String)>[];
    String relay(Uri target, RelayKind kind, String extension) {
      seen.add((target.toString(), kind, extension));
      return 'http://tv/${seen.length}.$extension';
    }

    final master = rewriteRelayPlaylist(
      '#EXTM3U\n'
      '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio/ja.m3u8"\n'
      '#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="frames.m3u8"\n'
      '#EXT-X-STREAM-INF:BANDWIDTH=9,AUDIO="a"\n'
      'v/1080.m3u8?t=1\n',
      base,
      relay,
    );
    final variant = rewriteRelayPlaylist(
      '#EXTM3U\n'
      '#EXT-X-KEY:METHOD=AES-128,URI="/key"\n'
      '#EXT-X-MAP:URI="init.mp4"\n'
      '#EXTINF:4,\n'
      'https://other.example/1.bin\n'
      '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://drm"\n',
      base,
      relay,
    );
    expect(master, isNot(contains('frames')));
    expect(variant, contains('skd://drm'));
    expect('$master$variant', isNot(contains('example')));
    expect(seen, [
      ('https://cdn.example/a/audio/ja.m3u8', RelayKind.playlist, 'm3u8'),
      ('https://cdn.example/a/v/1080.m3u8?t=1', RelayKind.playlist, 'm3u8'),
      ('https://cdn.example/key', RelayKind.key, 'key'),
      ('https://cdn.example/a/init.mp4', RelayKind.segment, 'mp4'),
      ('https://other.example/1.bin', RelayKind.segment, 'm4s'),
    ]);
  });

  test('a playlist tells whether the video is live and how long', () {
    final base = Uri.parse('https://cdn.example/v.m3u8');
    final live = RelayPlaylist.parse('#EXTM3U\n#EXTINF:4,\n1.ts\n', base);
    expect((live.live, live.isMaster, live.encrypted), (true, false, false));
    final master = RelayPlaylist.parse(
      '#EXTM3U\n#EXT-X-STREAM-INF:CODECS="hvc1.2, mp4a.40.2"\nv.m3u8\n',
      base,
    );
    expect(master.variants.single.path, '/v.m3u8');
    expect(master.codecs, {'hvc1.2', 'mp4a.40.2'});
    expect(master.live, isFalse);
  });

  test('subtitles become WebVTT and follow the delay', () {
    expect(
      webVttFromCues(cues, delay: const Duration(milliseconds: 500)),
      'WEBVTT\n\n00:00:00.500 --> 00:00:02.500\n'
      'Tom &amp; &lt;Jerry&gt;\nПривет\n\n',
    );
    // The same shift as on this device.
    expect(
      cues.first.contains(
        const Duration(milliseconds: 600),
        const Duration(milliseconds: 500),
      ),
      isTrue,
    );
  });

  test('a file is known by its first bytes', () {
    expect(sniffMediaType(FakeVideoSite.segment), 'video/mp2t');
    expect(sniffMediaType([0, 0, 0, 24, ...'ftyp'.codeUnits]), 'video/mp4');
    expect(
      sniffMediaType([0x1a, 0x45, 0xdf, 0xa3, ...'matroska'.codeUnits]),
      'video/x-matroska',
    );
    expect(sniffMediaType(FakeVideoSite.picture), isNull);
    expect(startsLikePicture(FakeVideoSite.picture), isTrue);
  });

  test('home networks come before virtual ones', () {
    expect(networkRank('en0', [192, 168, 1, 2]), 3);
    expect(networkRank('Wi-Fi', [10, 0, 0, 2]), 3);
    expect(networkRank('utun4', [10, 8, 0, 2]), 1);
    expect(networkRank('vEthernet (WSL)', [172, 20, 0, 1]), 1);
    expect(networkRank('en0', [84, 12, 3, 4]), 0);
  });
}
