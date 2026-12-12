import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'mirushin_id_captcha_token.dart';

Future<String> openCaptchaWindow(Uri page, String state) async {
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
      result.completeError(
        StateError('Browser verification window was closed'),
      );
    }
  });
  try {
    return await result.future.timeout(const Duration(minutes: 4));
  } finally {
    closePoll.cancel();
    web.window.removeEventListener('message', onMessage);
    if (!popup.closed) popup.close();
  }
}
