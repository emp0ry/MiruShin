import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'oauth_token_bundle.dart';

/// Desktop callback server for the OAuth2 authorization-code flow used by the
/// MyAnimeList and Shikimori trackers. The redirect URI points at
/// `http://localhost:<port>/token`; the browser arrives with `?code=...` which
/// is captured directly (no URL-fragment dance, unlike AniList's implicit flow).
class OAuthCodeListener {
  OAuthCodeListener(this._servers, this._completer);

  final List<HttpServer> _servers;
  final Completer<OAuthCodeResult?> _completer;

  Future<OAuthCodeResult?> wait() {
    return _completer.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () => null,
    );
  }

  Future<void> cancel() async {
    if (!_completer.isCompleted) {
      _completer.complete(null);
    }
    for (final HttpServer server in _servers) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }
}

// Ensures only one desktop listener is alive at a time.
OAuthCodeListener? _activeListener;

Future<OAuthCodeListener> startOAuthCodeListener({
  required int port,
  String? expectedState,
  String? expectedPath,
}) async {
  final OAuthCodeListener? previous = _activeListener;
  _activeListener = null;
  await previous?.cancel();

  final List<HttpServer> servers = await _bindServers(port);
  final Completer<OAuthCodeResult?> completer = Completer<OAuthCodeResult?>();

  Future<void> closeServers() async {
    for (final HttpServer server in servers) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }

  Future<void> handleRequest(HttpRequest request) async {
    final parameters = request.uri.queryParametersAll;
    final uri = request.requestedUri;
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.headers.set('Referrer-Policy', 'no-referrer');
    // An unrelated browser navigation, old attempt or another application's
    // redirect must not claim (or cancel) the current listener.
    if (request.method != 'GET' ||
        !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host) ||
        uri.port != port ||
        (expectedPath != null && request.uri.path != expectedPath) ||
        (expectedState != null &&
            request.uri.queryParameters['state'] != expectedState) ||
        [
          'code',
          'state',
          'error',
        ].any((name) => (parameters[name]?.length ?? 0) > 1) ||
        parameters.containsKey('code') == parameters.containsKey('error')) {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
      return;
    }
    final String? code = request.uri.queryParameters['code'];
    final String? state = request.uri.queryParameters['state'];
    final String? error = request.uri.queryParameters['error'];

    request.response.headers.contentType = ContentType.html;
    request.response.write(
      code != null && code.trim().isNotEmpty ? _successPage : _failurePage,
    );
    await request.response.close();

    if (!completer.isCompleted && code != null && code.trim().isNotEmpty) {
      completer.complete(OAuthCodeResult(code: code.trim(), state: state));
      _activeListener = null;
      await closeServers();
    } else if (!completer.isCompleted && error != null) {
      completer.complete(null);
      _activeListener = null;
      await closeServers();
    }
  }

  for (final HttpServer server in servers) {
    server.listen(handleRequest);
  }

  final OAuthCodeListener listener = OAuthCodeListener(servers, completer);
  _activeListener = listener;
  return listener;
}

Future<List<HttpServer>> _bindServers(int port) async {
  final List<HttpServer> servers = <HttpServer>[];
  Object? lastError;

  // Bind both loopback families explicitly on every desktop platform. Safari
  // commonly resolves `localhost` to 127.0.0.1 while a dual-stack IPv6 Dart
  // socket on macOS does not reliably accept that IPv4 connection.
  try {
    servers.add(await HttpServer.bind(InternetAddress.loopbackIPv4, port));
  } catch (error) {
    // Never split ownership of localhost between two installed applications.
    // Tolerate only an unavailable address family (for IPv4-only machines).
    if (error is! SocketException ||
        !const {
          47,
          49,
          97,
          99,
          10047,
          10049,
        }.contains(error.osError?.errorCode)) {
      for (final bound in servers) {
        await bound.close(force: true);
      }
      rethrow;
    }
    lastError = error;
    if (kDebugMode) {
      debugPrint('[Tracker OAuth] Failed to bind 127.0.0.1:$port: $error');
    }
  }

  try {
    servers.add(
      await HttpServer.bind(InternetAddress.loopbackIPv6, port, v6Only: true),
    );
  } catch (error) {
    // Never split ownership of localhost between two installed applications.
    // Tolerate only an unavailable address family (for IPv4-only machines).
    if (error is! SocketException ||
        !const {
          47,
          49,
          97,
          99,
          10047,
          10049,
        }.contains(error.osError?.errorCode)) {
      for (final bound in servers) {
        await bound.close(force: true);
      }
      rethrow;
    }
    lastError = error;
    if (kDebugMode) {
      debugPrint('[Tracker OAuth] Failed to bind [::1]:$port: $error');
    }
  }

  if (servers.isEmpty) {
    throw lastError ?? StateError('Failed to bind localhost:$port');
  }

  return servers;
}

const String _successPage = '''
<!DOCTYPE html>
<html>
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>MiruShin Login</title>
    <style>
      :root { color-scheme: light dark; }
      body { margin: 0; min-height: 100vh; display: grid; place-items: center;
        font-family: system-ui, -apple-system, Segoe UI, sans-serif;
        background: Canvas; color: CanvasText; }
      .card { max-width: 560px; margin: 24px; border: 1px solid rgba(127,127,127,0.35);
        border-radius: 16px; padding: 20px; background: rgba(127,127,127,0.08); }
    </style>
  </head>
  <body>
    <div class="card">
      <h1>Success</h1>
      <p>You can close this tab and return to MiruShin.</p>
    </div>
    <script>try { history.replaceState({}, document.title, '/'); } catch (e) {}</script>
  </body>
</html>
''';

const String _failurePage = '''
<!DOCTYPE html>
<html>
  <head><meta charset="utf-8" /><title>MiruShin Login</title></head>
  <body>
    <p>No authorization code was found. You can close this tab and try again.</p>
  </body>
</html>
''';
