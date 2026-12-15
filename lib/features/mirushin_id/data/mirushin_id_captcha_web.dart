import 'dart:async';
import 'dart:js_interop';

import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

import 'auth_attempt.dart';
import 'mirushin_id_captcha_token.dart';

Future<String> openCaptchaWindow(
  Uri page,
  String state,
  Future<void> cancelled,
) async {
  final receiver = web.window.location.origin;
  final fragment = Uri(
    queryParameters: {'state': state, 'origin': receiver},
  ).query;
  final popup = web.window.open(
    page.replace(fragment: fragment).toString(),
    '_blank',
    'popup',
  );
  if (popup == null) {
    throw StateError('Browser verification window was blocked');
  }

  final result = Completer<String>();
  final onMessage = ((web.MessageEvent event) {
    final data = event.data;
    if (event.origin != page.origin ||
        event.source?.strictEquals(popup).toDart != true ||
        data == null ||
        !data.isA<JSString>()) {
      return;
    }
    final message = (data as JSString).toDart;
    final prefix = 'mirushin-id-captcha:$state:';
    if (message.length > prefix.length + 2048 || !message.startsWith(prefix)) {
      return;
    }
    final token = message.substring(prefix.length);
    if (isMirushinCaptchaToken(token) && !result.isCompleted) {
      result.complete(token);
    }
  }).toJS;
  web.window.addEventListener('message', onMessage);
  final closePoll = Timer.periodic(const Duration(seconds: 1), (_) {
    if (popup.closed && !result.isCompleted) {
      result.completeError(const AuthCancelled());
    }
  });
  try {
    return await Future.any([
      result.future,
      cancelled.then<String>((_) => throw const AuthCancelled()),
    ]);
  } finally {
    closePoll.cancel();
    web.window.removeEventListener('message', onMessage);
    if (!popup.closed) popup.close();
  }
}

/// Safari may sever window.opener when Google changes browsing context groups.
/// Seed only this popup with an independent channel name before it leaves our
/// origin. Neither the channel name nor the in-memory verifier travels in a URL.
Future<String> openGoogleWindow(
  Uri authorization,
  Uri redirect,
  Future<String> result,
) async {
  final attempt = redirect.queryParameters['attempt'];
  if (attempt == null || web.window.location.origin != redirect.origin) {
    throw StateError('Incorrect sign-in origin');
  }
  final popup = web.window.open('about:blank', '_blank', 'popup');
  if (popup == null) throw StateError('Sign-in popup blocked');
  final received = Completer<String>();
  void receive(web.MessageEvent event) {
    final data = event.data;
    if (received.isCompleted ||
        event.origin != redirect.origin ||
        data == null ||
        !data.isA<JSString>()) {
      return;
    }
    final message = (data as JSString).toDart;
    final prefix = 'mirushin-id-google:$attempt:';
    if (!message.startsWith(prefix)) return;
    final payload = message.substring(prefix.length);
    if (payload == 'cancel') {
      received.completeError(const AuthCancelled());
      return;
    }
    if (RegExp(r'^[A-Za-z0-9_-]{8,256}$').hasMatch(payload)) {
      received.complete(payload);
    }
  }

  final listener = ((web.MessageEvent event) {
    if (event.source?.strictEquals(popup).toDart == true) receive(event);
  }).toJS;
  web.BroadcastChannel? channel;
  Timer? poll;
  try {
    web.window.addEventListener('message', listener);
    try {
      final binding = const Uuid().v4();
      channel = web.BroadcastChannel('mirushin-id-google:$binding');
      channel.addEventListener('message', receive.toJS);
      popup.sessionStorage.setItem('mirushin-id-google:$attempt', binding);
    } catch (_) {
      channel?.close();
      channel = null;
    }
    // A severed WindowProxy reports closed even during account selection.
    // In that case cancellation is explicit or via the bounded deadline.
    if (channel == null) {
      poll = Timer.periodic(const Duration(seconds: 1), (_) {
        if (popup.closed && !received.isCompleted) {
          received.completeError(const AuthCancelled());
        }
      });
    }
    popup.location.replace(authorization.toString());
    return await Future.any([
      received.future,
      result,
    ]).timeout(const Duration(minutes: 5));
  } finally {
    poll?.cancel();
    channel?.close();
    web.window.removeEventListener('message', listener);
    if (!popup.closed) popup.close();
  }
}
