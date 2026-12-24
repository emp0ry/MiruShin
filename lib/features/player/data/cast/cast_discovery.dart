import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../engine/media_relay.dart';
import 'cast_device.dart';

/// Lists the Cast devices around, again each time the list changes.
///
/// Apple systems let apps search only through Bonjour. Everywhere else a small
/// DNS query does, without a permission or a plugin.
Stream<List<CastDevice>> findCastDevices() =>
    defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS
    ? _bonjourDevices()
    : multicastCastDevices();

const EventChannel _bonjour = EventChannel('mirushin/tv/devices');

Stream<List<CastDevice>> _bonjourDevices() =>
    _bonjour.receiveBroadcastStream().map(
      (Object? found) => <CastDevice>[
        if (found is List)
          for (final Object? entry in found)
            if (entry is Map && '${entry['host'] ?? ''}'.isNotEmpty)
              CastDevice.fromRecord(
                instance: entry['name'] as String? ?? '',
                host: entry['host'] as String? ?? '',
                port: entry['port'] as int? ?? 8009,
                details: <String, String>{
                  if (entry['details'] case final Map<Object?, Object?> details)
                    for (final MapEntry<Object?, Object?>(:key, :value)
                        in details.entries)
                      '$key': '$value',
                },
              ),
      ],
    );

const String _service = '_googlecast._tcp.local';
const List<Duration> _pauses = <Duration>[
  Duration(milliseconds: 500),
  Duration(seconds: 1),
  Duration(seconds: 3),
  Duration(seconds: 6),
];

/// Asks the network with multicast DNS. The question leaves from a port of its
/// own, so devices answer straight to it.
@visibleForTesting
Stream<List<CastDevice>> multicastCastDevices({
  InternetAddress? group,
  int port = 5353,
  Future<List<InternetAddress>> Function()? addresses,
}) {
  final InternetAddress target = group ?? InternetAddress('224.0.0.251');
  final List<RawDatagramSocket> sockets = <RawDatagramSocket>[];
  final DnsRecords records = DnsRecords();
  List<CastDevice> known = const <CastDevice>[];
  Timer? timer;
  bool closed = false;
  late final StreamController<List<CastDevice>> out;

  void ask(int round) {
    if (closed) return;
    final Uint8List question = dnsQuestion(_service);
    for (final RawDatagramSocket socket in sockets) {
      try {
        socket.send(question, target, port);
      } on Object {
        // This network does not take the question. Others may.
      }
    }
    timer = Timer(
      round < _pauses.length ? _pauses[round] : const Duration(seconds: 10),
      () => ask(round + 1),
    );
  }

  Future<void> start() async {
    final List<InternetAddress> own = await (addresses ?? homeAddresses)();
    for (final InternetAddress address in own) {
      if (closed) return;
      try {
        final RawDatagramSocket socket = await RawDatagramSocket.bind(
          address,
          0,
        );
        if (closed) return socket.close();
        try {
          socket.setRawOption(
            RawSocketOption(
              RawSocketOption.levelIPv4,
              RawSocketOption.IPv4MulticastInterface,
              address.rawAddress,
            ),
          );
        } on Object {
          // The system then chooses the network itself.
        }
        sockets.add(socket);
        socket.listen((RawSocketEvent event) {
          if (event != RawSocketEvent.read) return;
          for (
            Datagram? packet = socket.receive();
            packet != null;
            packet = socket.receive()
          ) {
            records.add(packet.data, packet.address);
          }
          final List<CastDevice> next = records.castDevices();
          if (closed || listEquals(next, known)) return;
          out.add(known = next);
        }, onError: (Object _) {});
      } on SocketException {
        // The address may be gone already.
      }
    }
    ask(0);
  }

  out = StreamController<List<CastDevice>>(
    onListen: () => unawaited(start()),
    onCancel: () {
      closed = true;
      timer?.cancel();
      for (final RawDatagramSocket socket in sockets) {
        socket.close();
      }
    },
  );
  return out.stream;
}

/// A question for all devices that offer [service].
@visibleForTesting
Uint8List dnsQuestion(String service) {
  final BytesBuilder out = BytesBuilder()
    ..add(<int>[0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final String label in service.split('.')) {
    final List<int> bytes = utf8.encode(label);
    out
      ..addByte(bytes.length)
      ..add(bytes);
  }
  // PTR, class IN, and an answer to this socket alone.
  out.add(<int>[0, 0, 12, 0x80, 1]);
  return out.toBytes();
}

/// What the devices have answered so far.
@visibleForTesting
class DnsRecords {
  static const int _limit = 512;

  final Set<String> _instances = <String>{};
  final Map<String, (String host, int port, InternetAddress from)> _services =
      <String, (String, int, InternetAddress)>{};
  final Map<String, Map<String, String>> _texts =
      <String, Map<String, String>>{};
  final Map<String, InternetAddress> _hosts = <String, InternetAddress>{};

  /// Reads one packet. Anything on the network can send one, so whatever does
  /// not fit is dropped.
  void add(Uint8List packet, InternetAddress from) {
    if (packet.length < 12 || _instances.length > _limit) return;
    final ByteData data = ByteData.sublistView(packet);
    if (data.getUint16(2) & 0x8000 == 0) return;
    try {
      int at = 12;
      for (int i = data.getUint16(4); i > 0; i--) {
        at = _name(packet, at).$2 + 4;
      }
      final int count =
          data.getUint16(6) + data.getUint16(8) + data.getUint16(10);
      for (int i = 0; i < count; i++) {
        final (String name, int next) = _name(packet, at);
        final int type = data.getUint16(next);
        final int ttl = data.getUint32(next + 4);
        final int length = data.getUint16(next + 8);
        final int body = next + 10;
        at = body + length;
        if (at > packet.length) return;
        _record(name, type, ttl, packet, data, body, length, from);
      }
    } on RangeError {
      return;
    } on FormatException {
      return;
    }
  }

  void _record(
    String name,
    int type,
    int ttl,
    Uint8List packet,
    ByteData data,
    int body,
    int length,
    InternetAddress from,
  ) {
    final String key = name.toLowerCase();
    switch (type) {
      case 12:
        final String instance = _name(packet, body).$1;
        if (!instance.toLowerCase().endsWith('.$_service')) return;
        // A device that goes to sleep says goodbye with no time left.
        ttl == 0 ? _instances.remove(instance) : _instances.add(instance);
      case 33:
        _services[key] = (
          _name(packet, body + 6).$1.toLowerCase(),
          data.getUint16(body + 4),
          from,
        );
      case 16:
        final Map<String, String> text = <String, String>{};
        int at = body;
        while (at < body + length) {
          final int size = packet[at];
          final String entry = utf8.decode(
            packet.sublist(at + 1, at + 1 + size),
            allowMalformed: true,
          );
          final int equals = entry.indexOf('=');
          if (equals > 0) {
            text[entry.substring(0, equals)] = entry.substring(equals + 1);
          }
          at += size + 1;
        }
        _texts[key] = text;
      case 1 when length == 4:
        // A device in two networks answers in each. One address is enough.
        _hosts[key] ??= InternetAddress.fromRawAddress(
          packet.sublist(body, body + 4),
        );
    }
  }

  List<CastDevice> castDevices() {
    final Map<String, CastDevice> found = <String, CastDevice>{};
    for (final String instance in _instances) {
      final String key = instance.toLowerCase();
      final (String, int, InternetAddress)? target = _services[key];
      if (target == null) continue;
      final CastDevice device = CastDevice.fromRecord(
        instance: instance.substring(0, instance.length - _service.length - 1),
        // The device answers itself, so its own address is a safe guess.
        host: (_hosts[target.$1] ?? target.$3).address,
        port: target.$2,
        details: _texts[key] ?? const <String, String>{},
      );
      found[device.id] = device;
    }
    return found.values.toList()
      ..sort((CastDevice a, CastDevice b) => a.name.compareTo(b.name));
  }

  /// A name and where it ends. Names may point back into the packet.
  static (String, int) _name(Uint8List packet, int start) {
    final List<String> labels = <String>[];
    int at = start;
    int? end;
    for (int steps = 0; steps < 64; steps++) {
      final int length = packet[at];
      if (length == 0) return (labels.join('.'), end ?? at + 1);
      if (length & 0xc0 == 0xc0) {
        end ??= at + 2;
        at = (length & 0x3f) << 8 | packet[at + 1];
        continue;
      }
      labels.add(
        utf8.decode(
          packet.sublist(at + 1, at + 1 + length),
          allowMalformed: true,
        ),
      );
      at += length + 1;
    }
    throw const FormatException('Endless name');
  }
}
