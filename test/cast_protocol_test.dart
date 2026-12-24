import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/player/data/cast/cast_channel.dart';
import 'package:mirushin/features/player/data/cast/cast_device.dart';
import 'package:mirushin/features/player/data/cast/cast_discovery.dart';
import 'package:mirushin/features/player/data/cast/cast_session.dart';

void main() {
  group('messages', () {
    test('have the layout of the protocol', () {
      final bytes = const CastMessage(
        source: 'a',
        destination: 'b',
        namespace: 'n',
        payload: '{}',
      ).encode();
      expect(bytes, [
        ...[0, 0, 0, 17],
        ...[0x08, 0, 0x12, 1, 0x61, 0x1a, 1, 0x62, 0x22, 1, 0x6e],
        ...[0x28, 0, 0x32, 2, 0x7b, 0x7d],
      ]);
    });

    test('survive any split on the way', () {
      final text = '{"title":"${'Чёрный клевер ' * 40}"}';
      final message = CastMessage(
        source: 'sender',
        destination: 'receiver-0',
        namespace: CastChannel.media,
        payload: text,
      ).encode();
      final stream = [...message, ...message, ...message];
      for (final size in [1, 3, 250, 4000]) {
        final frames = CastFrames();
        final read = <CastMessage>[
          for (var at = 0; at < stream.length; at += size)
            for (final frame in frames.add(
              stream.sublist(at, (at + size).clamp(0, stream.length)),
            ))
              CastMessage.decode(frame)!,
        ];
        expect(read.map((message) => message.payload), [text, text, text]);
        expect(read.first.namespace, CastChannel.media);
      }
    });

    test('that do not fit are refused', () {
      expect(
        () => CastFrames().add([0x7f, 0, 0, 0, 1]).toList(),
        throwsFormatException,
      );
      expect(
        () => CastMessage.decode(Uint8List.fromList([0x32, 9, 1])),
        throwsFormatException,
      );
      // A binary message has no text and no meaning here.
      expect(
        CastMessage.decode(Uint8List.fromList([0x28, 1, 0x3a, 1, 5])),
        isNull,
      );
    });
  });

  test('the own address nearest to the TV comes first', () {
    List<String> order(String tv, List<String> own) => [
      for (final address in nearestFirst(
        own.map(InternetAddress.new).toList(),
        InternetAddress(tv),
      ))
        address.address,
    ];
    expect(
      order('192.168.10.18', ['10.8.0.2', '192.168.1.4', '192.168.10.13']),
      ['192.168.10.13', '192.168.1.4', '10.8.0.2'],
    );
    expect(order('10.0.0.5', ['192.168.1.4', '192.168.1.9']), [
      '192.168.1.4',
      '192.168.1.9',
    ]);
  });

  group('status', () {
    test('speed 0 means that the TV is still reading', () {
      CastMediaStatus read(double rate, [CastMediaStatus? before]) =>
          CastMediaStatus.parse({
            'mediaSessionId': 1,
            'playerState': 'PLAYING',
            'currentTime': 60,
            'playbackRate': rate,
          }, before)!;
      final playing = read(1.5);
      expect((playing.rate, playing.waiting), (1.5, false));
      final waiting = read(0, playing);
      expect((waiting.rate, waiting.waiting), (1.5, true));
      expect(read(0).rate, 1);
    });

    test('keeps what the TV reports only once', () {
      final first = CastMediaStatus.parse({
        'mediaSessionId': 3,
        'playerState': 'BUFFERING',
        'currentTime': 12.5,
        'media': {'duration': 1420.25},
        'videoInfo': {'width': 1920, 'height': 1080},
      });
      final next = CastMediaStatus.parse({
        'mediaSessionId': 3,
        'playerState': 'PLAYING',
        'currentTime': 13,
        'playbackRate': 1.5,
      }, first)!;
      expect(next.player, CastPlayerState.playing);
      expect(next.position, const Duration(seconds: 13));
      expect(next.duration, const Duration(milliseconds: 1420250));
      expect((next.width, next.height, next.rate), (1920, 1080, 1.5));

      final other = CastMediaStatus.parse({
        'mediaSessionId': 4,
        'playerState': 'IDLE',
        'extendedStatus': {'playerState': 'LOADING'},
      }, next)!;
      expect(other.player, CastPlayerState.loading);
      expect(other.duration, Duration.zero);
      expect(CastMediaStatus.parse({'playerState': 'IDLE'}), isNull);
    });
  });

  group('search', () {
    final home = InternetAddress('192.168.1.7');

    test('asks for Chromecast devices', () {
      expect(dnsQuestion('_googlecast._tcp.local'), [
        ...[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0],
        ...[11, ...'_googlecast'.codeUnits, 4, ...'_tcp'.codeUnits],
        ...[5, ...'local'.codeUnits, 0, 0, 12, 0x80, 1],
      ]);
    });

    test('reads a TV, a speaker and a goodbye', () {
      final records = DnsRecords()
        ..add(_answer('TV-1', name: 'Гостиная', abilities: 4101), home)
        ..add(_answer('Speaker-1', name: 'Kitchen', abilities: 4), home);
      final found = records.castDevices();
      expect(found, const [
        CastDevice(
          id: 'id-Speaker-1',
          name: 'Kitchen',
          model: 'Chromecast',
          host: '192.168.1.50',
          hasVideo: false,
        ),
        CastDevice(
          id: 'id-TV-1',
          name: 'Гостиная',
          model: 'Chromecast',
          host: '192.168.1.50',
        ),
      ]);

      records.add(_answer('TV-1', name: 'Гостиная', ttl: 0), home);
      expect(records.castDevices().single.name, 'Kitchen');
    });

    test('takes the sender when the address is missing', () {
      final records = DnsRecords()
        ..add(_answer('TV-1', name: 'TV', address: false), home);
      expect(records.castDevices().single.host, '192.168.1.7');
    });

    test('ignores questions, foreign services and broken packets', () {
      final whole = _answer('TV-1', name: 'TV');
      final records = DnsRecords()
        ..add(dnsQuestion('_googlecast._tcp.local'), home)
        ..add(
          _answer('Printer', name: 'Printer', service: '_ipp._tcp.local'),
          home,
        )
        // A name that points at itself.
        ..add(
          Uint8List.fromList([
            ...[0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0],
            ...[0xc0, 12, 0, 12, 0, 1, 0, 0, 0, 9, 0, 2, 0xc0, 12],
          ]),
          home,
        );
      for (var length = 0; length < whole.length; length++) {
        DnsRecords()
          ..add(Uint8List.sublistView(whole, 0, length), home)
          ..castDevices();
      }
      expect(records.castDevices(), isEmpty);
    });

    test('finds a device over the network', () async {
      final loopback = InternetAddress.loopbackIPv4;
      final device = await RawDatagramSocket.bind(loopback, 0);
      addTearDown(device.close);
      device.listen((event) {
        final question = device.receive();
        if (question == null) return;
        expect(question.data, dnsQuestion('_googlecast._tcp.local'));
        device.send(
          _answer('TV-1', name: 'TV'),
          question.address,
          question.port,
        );
      });
      final found = await multicastCastDevices(
        group: loopback,
        port: device.port,
        addresses: () async => [loopback],
      ).first.timeout(const Duration(seconds: 5));
      expect(found.single.name, 'TV');
      expect(found.single.host, '192.168.1.50');
    });
  });
}

/// What a device answers: its name, where it is and what it can do.
Uint8List _answer(
  String instance, {
  required String name,
  int abilities = 5,
  int ttl = 120,
  bool address = true,
  String service = '_googlecast._tcp.local',
}) {
  List<int> text(String value) {
    final bytes = utf8.encode(value);
    return [bytes.length, ...bytes];
  }

  List<int> domain(String value) => [
    for (final label in value.split('.')) ...text(label),
    0,
  ];
  List<int> record(List<int> name, int type, List<int> body) => [
    ...name,
    ...[0, type, 0x80, 1, 0, 0, 0, ttl, body.length >> 8, body.length & 0xff],
    ...body,
  ];

  final owner = domain(service);
  final full = [...text(instance), ...owner];
  final records = [
    // The full name points back to the service in the same packet.
    record(owner, 12, [...text(instance), 0xc0, 12]),
    record(full, 16, [
      ...text('id=id-$instance'),
      ...text('fn=$name'),
      ...text('md=Chromecast'),
      ...text('ca=$abilities'),
    ]),
    record(full, 33, [0, 0, 0, 0, 0x1f, 0x49, ...domain('box.local')]),
    if (address) record(domain('box.local'), 1, [192, 168, 1, 50]),
  ];
  return Uint8List.fromList([
    ...[0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, records.length - 1],
    for (final record in records) ...record,
  ]);
}
