import 'dart:js_interop';
import 'dart:ui';

import 'package:web/web.dart' as web;

extension type _GestureEvent(JSObject _) implements web.Event {
  external double get scale;
  external double? get clientX;
  external double? get clientY;
}

/// Desktop Safari emits WebKit gesture events instead of Ctrl-wheel signals.
/// Touchscreens already send pointer pairs to the reader.
VoidCallback? listenReaderZoom(bool Function(double, Offset?) apply) {
  if (web.window.navigator.maxTouchPoints > 0) return null;
  var previous = 1.0;
  var accepted = false;
  final handle = ((_GestureEvent event) {
    final start = event.type == 'gesturestart';
    if (start) {
      previous = 1;
      accepted = true;
    }
    if (!accepted || !event.scale.isFinite || event.scale <= 0) return;
    final x = event.clientX, y = event.clientY;
    final point = x == null || y == null ? null : Offset(x, y);
    accepted = apply(event.scale / previous, point);
    previous = event.scale;
    if (accepted) event.preventDefault();
    if (event.type == 'gestureend') accepted = false;
  }).toJS;
  const events = ['gesturestart', 'gesturechange', 'gestureend'];
  for (final type in events) {
    web.window.addEventListener(type, handle);
  }
  return () {
    for (final type in events) {
      web.window.removeEventListener(type, handle);
    }
  };
}
