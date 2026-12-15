import 'dart:async';

import 'package:http/http.dart' as http;

class AuthCancelled implements Exception {
  const AuthCancelled();
}

/// A login attempt owns its browser and HTTP requests. A Supabase refresh or
/// settings RPC running concurrently outside this zone must stay independent.
class AuthAttempt {
  final _stop = Completer<void>();
  Future<void> get cancelled => _stop.future;
  bool get stopped => _stop.isCompleted;

  void cancel() {
    if (!stopped) _stop.complete();
  }

  void check() {
    if (stopped) throw const AuthCancelled();
  }

  Future<T> run<T>(Future<T> Function() action) => runZoned(
    () => Future.any([
      Future.sync(action),
      cancelled.then<T>((_) => throw const AuthCancelled()),
    ]),
    zoneValues: {AuthAttempt: this},
  );
}

/// Discard late responses before the auth SDK can install their sessions.
/// The HTTP body is small JSON for these requests. Streaming media, realtime
/// and database requests are outside the attempt.
class AccountHttpClient extends http.BaseClient {
  AccountHttpClient(this.inner);
  final http.Client inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final attempt = Zone.current[AuthAttempt] as AuthAttempt?;
    // GoTrue clears the local session before it requests remote revocation.
    // Closing the account route must never abort that last request.
    if (attempt == null ||
        !request.url.path.startsWith('/auth/v1/') ||
        request.url.path == '/auth/v1/logout') {
      return inner.send(request);
    }
    attempt.check();
    final copy =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: attempt.cancelled,
          )
          ..followRedirects = false
          ..headers.addAll(request.headers)
          ..bodyBytes = await request.finalize().toBytes();
    attempt.check();
    final response = await inner.send(copy);
    final body = await response.stream.toBytes();
    attempt.check();
    return http.StreamedResponse(
      Stream.value(body),
      response.statusCode,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
      request: request,
    );
  }

  @override
  void close() => inner.close();
}
