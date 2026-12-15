import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../shared/models/anilist_models.dart';
import 'oauth_callback_page.dart';
import 'oauth_provider_label.dart';

class AniListOAuthListener {
  AniListOAuthListener(this._servers, this._completer);

  final List<HttpServer> _servers;
  final Completer<AniListOAuthResult?> _completer;

  Future<AniListOAuthResult?> wait() {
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
AniListOAuthListener? _activeListener;

Future<AniListOAuthListener> startAniListOAuthListener({
  required int port,
}) async {
  // Cancel any previous listener before rebinding the port.
  final AniListOAuthListener? previous = _activeListener;
  _activeListener = null;
  await previous?.cancel();

  final List<HttpServer> servers = await _bindOAuthServers(port);
  final Completer<AniListOAuthResult?> completer =
      Completer<AniListOAuthResult?>();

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
    if (request.uri.path == '/') {
      writeCallbackPage(
        request.response,
        OAuthProviderLabel.aniList,
        CallbackPage.waiting,
      );
      await request.response.close();
      return;
    }

    if (request.uri.path == '/token') {
      String? token = request.uri.queryParameters['access_token'];
      String? expiresIn = request.uri.queryParameters['expires_in'];
      String? error = request.uri.queryParameters['error'];

      if (request.method.toUpperCase() == 'POST') {
        final List<int> bytes = await request.fold<List<int>>(
          <int>[],
          (List<int> previous, List<int> element) => previous..addAll(element),
        );
        final Map<String, String> body = Uri.splitQueryString(
          utf8.decode(bytes),
        );
        token = body['access_token'] ?? token;
        expiresIn = body['expires_in'] ?? expiresIn;
        error = body['error'] ?? error;
      }

      writeCallbackPage(
        request.response,
        OAuthProviderLabel.aniList,
        token != null && token.trim().isNotEmpty
            ? CallbackPage.success
            : error == 'access_denied'
            ? CallbackPage.denied
            : CallbackPage.error,
      );
      await request.response.close();

      final int validSeconds = int.tryParse(expiresIn ?? '') ?? 31536000;
      if (!completer.isCompleted && token != null && token.trim().isNotEmpty) {
        completer.complete(
          AniListOAuthResult(
            accessToken: token.trim(),
            expiresAt: DateTime.now().add(Duration(seconds: validSeconds)),
          ),
        );
        _activeListener = null;
        await closeServers();
      } else if (!completer.isCompleted && error != null) {
        completer.complete(null);
        _activeListener = null;
        await closeServers();
      }
      return;
    }

    request.response.statusCode = 404;
    await request.response.close();
  }

  for (final HttpServer server in servers) {
    server.listen(handleRequest);
  }

  final AniListOAuthListener listener = AniListOAuthListener(
    servers,
    completer,
  );
  _activeListener = listener;
  return listener;
}

Future<List<HttpServer>> _bindOAuthServers(int port) async {
  final List<HttpServer> servers = <HttpServer>[];
  Object? lastError;

  // Bind IPv4 and IPv6 independently. A single IPv6 socket with v6Only=false
  // is not a portable dual-stack localhost listener (notably with Safari on
  // macOS), so it can leave a valid OAuth redirect with no reachable server.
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
      debugPrint('[AniList OAuth] Failed to bind 127.0.0.1:$port: $error');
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
      debugPrint('[AniList OAuth] Failed to bind [::1]:$port: $error');
    }
  }

  if (servers.isEmpty) {
    throw lastError ?? StateError('Failed to bind localhost:$port');
  }

  return servers;
}
