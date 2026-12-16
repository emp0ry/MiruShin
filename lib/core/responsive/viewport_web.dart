import 'dart:js_interop';
import 'package:flutter/widgets.dart';

@JS('miruViewport')
external JSObject? get _viewport;
@JS('miruViewport.observe')
external JSFunction _observe(JSFunction callback);
@JS('miruViewport.paint')
external void _paint(String color, bool dark);

VoidCallback observe(ValueChanged<EdgeInsets> listener) {
  if (_viewport == null) return () {};
  final disconnect = _observe(
    ((double l, double t, double r, double b) {
      listener(EdgeInsets.fromLTRB(l, t, r, b));
    }).toJS,
  );
  return () => disconnect.callAsFunction();
}

void paint(Color color, bool dark) {
  if (_viewport == null) return;
  final hex = (color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0');
  _paint('#$hex', dark);
}
