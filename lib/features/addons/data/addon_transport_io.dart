import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/addon_urls.dart';
import 'addon_transport.dart';

const bool available = true;
const Duration _timeout = Duration(seconds: 12);

Future<AddonPayload> fetch(
  Uri uri, {
  required bool allowLocal,
  required AddonCancellation cancellation,
  required int maxBytes,
  required String accept,
}) async {
  final HttpClient client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = _timeout;
  var stopped = false;
  final Set<ConnectionTask<Socket>> connections = {};
  final AddonCancellation done = AddonCancellation();
  final String origin = uri.origin;

  void stop() {
    stopped = true;
    for (final ConnectionTask<Socket> task in connections) {
      task.cancel();
    }
    client.close(force: true);
  }

  client.connectionFactory = (Uri target, String? proxyHost, int? _) async {
    final List<InternetAddress> addresses = await _resolveAllowed(
      target,
      allowLocal,
    );
    cancellation.check();
    if (stopped || proxyHost != null) {
      throw const AddonException('The addon request ended.');
    }
    // Connect to the validated address. HttpClient still uses the URL hostname
    // for certificate validation and TLS server name.
    final ConnectionTask<Socket> task = await Socket.startConnect(
      addresses.first,
      target.port,
    );
    if (stopped) {
      task.cancel();
    } else {
      connections.add(task);
    }
    return task;
  };

  Future<AddonPayload> request() async {
    Uri current = uri;
    for (int redirects = 0; redirects <= 3; redirects++) {
      cancellation.check();
      if (stopped) throw const AddonException('Addon request ended.');
      addonHttpUri(current.toString());
      if (current.origin != origin ||
          (!allowLocal &&
              (current.scheme != 'https' || isLocalAddonHost(current.host)))) {
        throw const AddonException(
          'Use HTTPS or authorize the addon’s local network address.',
        );
      }
      final HttpClientRequest request = await client.getUrl(current);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, accept);
      final HttpClientResponse response = await request.close();
      if (<int>{301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final String? location = response.headers.value(
          HttpHeaders.locationHeader,
        );
        final Uri? next = location == null ? null : current.resolve(location);
        if (next == null || next.origin != origin || redirects == 3) {
          throw const AddonException(
            'The addon redirected outside its origin or too many times.',
          );
        }
        current = next;
        continue;
      }
      if (response.statusCode != 200) {
        throw AddonException(
          'The addon server returned HTTP ${response.statusCode}.',
          status: response.statusCode,
        );
      }
      if (response.contentLength > maxBytes) {
        throw const AddonException('The addon response is too large.');
      }
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in response) {
        cancellation.check();
        if (bytes.length + chunk.length > maxBytes) {
          throw const AddonException('The addon response is too large.');
        }
        bytes.add(chunk);
      }
      return AddonPayload(
        bytes.takeBytes(),
        cacheControl: response.headers[HttpHeaders.cacheControlHeader]?.join(
          ',',
        ),
        contentType: response.headers.value(HttpHeaders.contentTypeHeader),
      );
    }
    throw const AddonException('Too many redirects.');
  }

  try {
    final AddonPayload result =
        await Future.any([
          request(),
          Future.any([
            cancellation.cancelled,
            done.cancelled,
          ]).then<AddonPayload>((_) {
            throw const AddonException('Addon request was cancelled.');
          }),
        ]).timeout(
          _timeout,
          onTimeout: () {
            throw const AddonException(
              'The addon request timed out. Check the server and try again.',
            );
          },
        );
    return result;
  } on SocketException {
    throw const AddonException(
      'Could not reach the addon. Check its address and network permission.',
    );
  } on HandshakeException {
    throw const AddonException(
      'MiruShin could not verify the addon server’s TLS certificate.',
    );
  } finally {
    done.cancel();
    stop();
  }
}

Future<void> validateMediaDestination(
  Uri uri, {
  required bool allowLocal,
}) async {
  await _resolveAllowed(uri, allowLocal).timeout(const Duration(seconds: 4));
}

Future<List<InternetAddress>> _resolveAllowed(Uri uri, bool allowLocal) async {
  final InternetAddress? literal = InternetAddress.tryParse(uri.host);
  final List<InternetAddress> addresses = literal == null
      ? await InternetAddress.lookup(uri.host)
      : [literal];
  if (addresses.isEmpty ||
      addresses.any((address) => !_allowedAddress(address, allowLocal))) {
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
