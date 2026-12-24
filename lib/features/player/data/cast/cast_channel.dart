import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/remote_playback.dart';
import '../../engine/media_relay.dart';

/// One message of the Cast protocol: JSON between two named ends.
class CastMessage {
  const CastMessage({
    required this.source,
    required this.destination,
    required this.namespace,
    required this.payload,
  });

  final String source;
  final String destination;
  final String namespace;
  final String payload;

  /// The message as it goes over the wire, with its length in front.
  Uint8List encode() {
    final BytesBuilder body = BytesBuilder()
      // protocol_version = CASTV2_1_0, payload_type = STRING
      ..add(const <int>[0x08, 0x00]);
    void text(int field, String value) {
      final List<int> bytes = utf8.encode(value);
      body.addByte(field << 3 | 2);
      int length = bytes.length;
      while (length > 0x7f) {
        body.addByte(length & 0x7f | 0x80);
        length >>= 7;
      }
      body
        ..addByte(length)
        ..add(bytes);
    }

    text(2, source);
    text(3, destination);
    text(4, namespace);
    body.add(const <int>[0x28, 0x00]);
    text(6, payload);
    final Uint8List message = body.takeBytes();
    return Uint8List(message.length + 4)
      ..buffer.asByteData().setUint32(0, message.length)
      ..setAll(4, message);
  }

  /// Null for messages without text, such as device authentication.
  static CastMessage? decode(Uint8List bytes) {
    int at = 0;
    int number() {
      int value = 0;
      for (int shift = 0; shift < 64; shift += 7) {
        if (at >= bytes.length) throw const FormatException('Cut off message.');
        final int byte = bytes[at++];
        value |= (byte & 0x7f) << shift;
        if (byte < 0x80) return value;
      }
      throw const FormatException('Invalid number.');
    }

    final Map<int, String> fields = <int, String>{};
    while (at < bytes.length) {
      final int key = number();
      switch (key & 7) {
        case 0:
          number();
        case 2:
          final int length = number();
          if (length < 0 || at + length > bytes.length) {
            throw const FormatException('Cut off message.');
          }
          if (key >> 3 != 7) {
            fields[key >> 3] = utf8.decode(
              Uint8List.sublistView(bytes, at, at + length),
              allowMalformed: true,
            );
          }
          at += length;
        default:
          throw const FormatException('Unknown field type.');
      }
    }
    final String? payload = fields[6];
    return payload == null
        ? null
        : CastMessage(
            source: fields[2] ?? '',
            destination: fields[3] ?? '',
            namespace: fields[4] ?? '',
            payload: payload,
          );
  }
}

/// Puts messages back together from the pieces a socket delivers.
class CastFrames {
  static const int _maxMessage = 1024 * 1024;

  final BytesBuilder _waiting = BytesBuilder(copy: false);

  Iterable<Uint8List> add(List<int> chunk) sync* {
    _waiting.add(chunk);
    if (_waiting.length < 4) return;
    final Uint8List bytes = _waiting.takeBytes();
    final ByteData view = ByteData.sublistView(bytes);
    int at = 0;
    while (at + 4 <= bytes.length) {
      final int length = view.getUint32(at);
      if (length > _maxMessage) throw const FormatException('Message too big.');
      if (at + 4 + length > bytes.length) break;
      yield Uint8List.sublistView(bytes, at + 4, at + 4 + length);
      at += 4 + length;
    }
    if (at < bytes.length) _waiting.add(Uint8List.sublistView(bytes, at));
  }
}

/// An open socket and the address of this device at its near end.
typedef CastLink = ({Socket socket, InternetAddress localAddress});

typedef CastConnector = Future<CastLink> Function(String host, int port);

const Duration _connectTime = Duration(seconds: 5);

/// Cast devices sign their own certificates, so there is no name to check.
Future<CastLink> connectCastSocket(String host, int port) async {
  final CastLink link = await connectFromHome(host, port);
  try {
    final Socket socket = await SecureSocket.secure(
      link.socket,
      host: host,
      onBadCertificate: (X509Certificate _) => true,
    ).timeout(_connectTime);
    return (socket: socket, localAddress: link.localAddress);
  } on Object {
    link.socket.destroy();
    rethrow;
  }
}

/// Connects from an address the TV can answer to.
///
/// [Socket.address] is the address of the other side, and nothing tells the
/// near one. So the connection starts from a known address, and one that
/// reaches the TV is also one the TV can read the video from.
Future<CastLink> connectFromHome(
  String host,
  int port, {
  Future<List<InternetAddress>> Function() addresses = homeAddresses,
}) async {
  Object? problem;
  for (final InternetAddress own in nearestFirst(
    await addresses(),
    InternetAddress(host),
  ).take(3)) {
    try {
      final Socket socket = await Socket.connect(
        host,
        port,
        sourceAddress: own,
        timeout: _connectTime,
      );
      return (socket: socket, localAddress: own);
    } on SocketException catch (error) {
      problem = error;
    }
  }
  throw problem ?? RemoteFailure.noNetwork;
}

/// Sorts [own] by how much of the address each shares with [other].
List<InternetAddress> nearestFirst(
  List<InternetAddress> own,
  InternetAddress other,
) {
  int shared(InternetAddress address) {
    final Uint8List a = address.rawAddress;
    final Uint8List b = other.rawAddress;
    if (a.length != b.length) return 0;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return i * 8 + 8 - (a[i] ^ b[i]).bitLength;
    }
    return a.length * 8;
  }

  // Equally near ones keep their order, the likeliest network first.
  final List<(int, int, InternetAddress)> sorted =
      <(int, int, InternetAddress)>[
        for (final (int index, InternetAddress address) in own.indexed)
          (shared(address), index, address),
      ]..sort((a, b) => a.$1 == b.$1 ? a.$2 - b.$2 : b.$1 - a.$1);
  return <InternetAddress>[for (final (_, _, address) in sorted) address];
}

typedef CastEvent = ({
  String source,
  String namespace,
  Map<String, Object?> data,
});

/// An open connection to a Cast device.
class CastChannel {
  CastChannel._(CastLink link)
    : _socket = link.socket,
      localAddress = link.localAddress;

  static const String connection = 'urn:x-cast:com.google.cast.tp.connection';
  static const String heartbeat = 'urn:x-cast:com.google.cast.tp.heartbeat';
  static const String receiver = 'urn:x-cast:com.google.cast.receiver';
  static const String media = 'urn:x-cast:com.google.cast.media';
  static const String platform = 'receiver-0';
  static const Duration _ping = Duration(seconds: 5);
  static const Duration _silence = Duration(seconds: 16);

  static Future<CastChannel> open(
    String host,
    int port, {
    CastConnector connect = connectCastSocket,
  }) async {
    final CastChannel channel = CastChannel._(await connect(host, port));
    channel._listen();
    return channel;
  }

  final Socket _socket;
  final String _name = 'sender-mirushin';
  final CastFrames _frames = CastFrames();
  final StreamController<CastEvent> _events =
      StreamController<CastEvent>.broadcast(sync: true);
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  final Completer<void> _done = Completer<void>();
  final Stopwatch _quiet = Stopwatch()..start();
  Timer? _timer;
  int _requestId = 0;

  Stream<CastEvent> get events => _events.stream;

  /// Completes when the connection has ended for any reason.
  Future<void> get done => _done.future;
  bool get isClosed => _done.isCompleted;

  /// The address of this device the TV can answer to.
  final InternetAddress localAddress;

  void _listen() {
    _socket.listen(
      _received,
      onError: (Object _) => close(),
      onDone: close,
      cancelOnError: true,
    );
    // Writing to a connection that has just broken reports here.
    unawaited(_socket.done.then((_) {}, onError: (Object _) => close()));
    join(platform);
    _timer = Timer.periodic(_ping, (_) {
      if (_quiet.elapsed > _silence) {
        close();
      } else {
        send(heartbeat, platform, const <String, Object?>{'type': 'PING'});
      }
    });
  }

  void join(String destination) => send(
    connection,
    destination,
    const <String, Object?>{'type': 'CONNECT', 'origin': <String, Object?>{}},
  );

  void send(String namespace, String destination, Map<String, Object?> data) {
    if (isClosed) return;
    try {
      _socket.add(
        CastMessage(
          source: _name,
          destination: destination,
          namespace: namespace,
          payload: jsonEncode(data),
        ).encode(),
      );
    } on Object {
      close();
    }
  }

  /// Sends a command and waits for its answer.
  Future<Map<String, Object?>> request(
    String namespace,
    String destination,
    Map<String, Object?> data, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (isClosed) throw const SocketException('Closed');
    final int id = ++_requestId;
    final Completer<Map<String, Object?>> answer = _pending[id] =
        Completer<Map<String, Object?>>();
    send(namespace, destination, <String, Object?>{...data, 'requestId': id});
    try {
      return await answer.future.timeout(timeout);
    } finally {
      _pending.remove(id);
    }
  }

  void _received(List<int> chunk) {
    _quiet.reset();
    try {
      for (final Uint8List frame in _frames.add(chunk)) {
        final CastMessage? message = CastMessage.decode(frame);
        if (message != null) _handle(message);
      }
    } on FormatException {
      close();
    }
  }

  void _handle(CastMessage message) {
    final Object? data;
    try {
      data = jsonDecode(message.payload);
    } on FormatException {
      return;
    }
    if (data is! Map<String, Object?>) return;
    if (message.namespace == heartbeat) {
      if (data['type'] == 'PING') {
        send(heartbeat, message.source, const <String, Object?>{
          'type': 'PONG',
        });
      }
      return;
    }
    final Object? id = data['requestId'];
    if (isClosed) return;
    _events.add((
      source: message.source,
      namespace: message.namespace,
      data: data,
    ));
    if (id is int) _pending.remove(id)?.complete(data);
  }

  void close() {
    if (_done.isCompleted) return;
    _done.complete();
    _timer?.cancel();
    for (final Completer<Map<String, Object?>> answer
        in _pending.values.toList()) {
      answer.completeError(const SocketException('Closed'));
    }
    _pending.clear();
    // An event that is just being delivered can be the reason to close.
    scheduleMicrotask(_events.close);
    _socket.destroy();
  }
}
