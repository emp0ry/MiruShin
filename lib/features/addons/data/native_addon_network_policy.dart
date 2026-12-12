import 'dart:io';
import 'dart:typed_data';

import '../protocol/addon_urls.dart';

Future<ConnectionTask<Socket>> startPinnedAddonConnection(
  Uri uri,
  InternetAddress address, {
  required Duration timeout,
}) async {
  final connection = await Socket.startConnect(address, uri.port);
  if (uri.scheme != 'https') return connection;

  var cancelled = false;
  Socket? pending;
  void cancel() {
    cancelled = true;
    connection.cancel();
    pending?.destroy();
  }

  final secured = connection.socket.then<Socket>((tcp) async {
    pending = tcp;
    if (cancelled) {
      tcp.destroy();
      throw const SocketException('Addon connection cancelled.');
    }
    // A custom HttpClient connection factory owns TLS. Use the original
    // hostname for SNI and certificate validation without resolving it again.
    final handshake =
        SecureSocket.secure(
          tcp,
          host: uri.host,
          supportedProtocols: const ['http/1.1'],
        ).then((socket) {
          if (cancelled) {
            socket.destroy();
            throw const SocketException('Addon connection cancelled.');
          }
          pending = socket;
          return socket;
        });
    return handshake.timeout(
      timeout,
      onTimeout: () {
        cancel();
        throw const SocketException('Addon TLS handshake timed out.');
      },
    );
  });
  return ConnectionTask.fromSocket(secured, cancel);
}

Future<List<InternetAddress>> resolveAllowedAddonAddresses(
  Uri uri,
  bool allowLocal, {
  bool requireLocal = false,
}) async {
  final InternetAddress? literal = InternetAddress.tryParse(uri.host);
  final List<InternetAddress> addresses = literal == null
      ? await InternetAddress.lookup(uri.host)
      : [literal];
  if (!allowLocal &&
      addresses.isNotEmpty &&
      addresses.every(
        (address) =>
            _allowedAddress(address, true) && !_allowedAddress(address, false),
      )) {
    throw const AddonLocalPermissionRequired();
  }
  if (addresses.isEmpty ||
      addresses.any((address) => !_allowedAddress(address, allowLocal)) ||
      (requireLocal &&
          addresses.any((address) => _allowedAddress(address, false)))) {
    throw const AddonException(
      'The addon address needs local network authorization or is restricted.',
    );
  }
  return addresses;
}

bool _allowedAddress(InternetAddress address, bool allowLocal) {
  final Uint8List b = address.rawAddress;
  if (b.length == 16) {
    if (b.take(10).every((int n) => n == 0) && b[10] == 255 && b[11] == 255) {
      return _allowedAddress(
        InternetAddress.fromRawAddress(b.sublist(12)),
        allowLocal,
      );
    }
    if (address.isLoopback || (b[0] & 0xfe) == 0xfc) return allowLocal;
    // Limit IPv6 to global unicast and reject transition and documentation ranges.
    return (b[0] & 0xe0) == 0x20 &&
        !(b[0] == 0x20 && b[1] == 0x02) &&
        !(b[0] == 0x20 &&
            b[1] == 0x01 &&
            (b[2] < 2 || (b[2] == 0x0d && b[3] == 0xb8)));
  }
  if (b.length != 4) return false;
  if (b[0] == 127 ||
      b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168)) {
    return allowLocal;
  }
  return b[0] != 0 &&
      b[0] < 224 &&
      !(b[0] == 169 && b[1] == 254) &&
      !(b[0] == 100 && (b[1] & 0xc0) == 64) &&
      !(b[0] == 192 && (b[1] == 0 || b[1] == 88)) &&
      !(b[0] == 198 &&
          (b[1] == 18 || b[1] == 19 || (b[1] == 51 && b[2] == 100))) &&
      !(b[0] == 203 && b[1] == 0 && b[2] == 113);
}
