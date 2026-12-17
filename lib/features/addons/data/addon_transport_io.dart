import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/addon_urls.dart';
import 'addon_transport.dart';
import 'native_addon_network_policy.dart';

const bool available = true;
const Duration _timeout = Duration(seconds: 12);

Future<AddonPayload> fetch(
  Uri uri, {
  required bool allowLocal,
  required AddonCancellation cancellation,
  required int maxBytes,
  required String accept,
  bool reader = false,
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
    final List<InternetAddress> addresses = await resolveAllowedAddonAddresses(
      target,
      allowLocal,
      requireLocal: target.scheme == 'http',
    );
    cancellation.check();
    if (stopped || proxyHost != null) {
      throw const AddonException('The addon request ended.');
    }
    final ConnectionTask<Socket> task = await startPinnedAddonConnection(
      target,
      addresses.first,
      timeout: _timeout,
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
      if (!allowLocal && isLocalAddonHost(current.host)) {
        throw const AddonLocalPermissionRequired();
      }
      if (current.origin != origin ||
          (!allowLocal && current.scheme != 'https')) {
        throw const AddonException(
          'Use HTTPS or authorize the addon’s local network address.',
        );
      }
      final HttpClientRequest request = await client.getUrl(current);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, accept);
      if (reader) {
        request.headers.set(
          HttpHeaders.refererHeader,
          'https://mirushin.emp0ry.com/',
        );
      }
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
