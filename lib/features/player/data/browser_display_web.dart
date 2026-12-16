import 'dart:js_interop';

@JS('miruPlayer.active')
external bool _active();
@JS('miruPlayer.supportsPip')
external bool _supportsPip();
@JS('miruPlayer.subscribe')
external void _subscribe(JSFunction callback);
@JS('miruPlayer.unsubscribe')
external void _unsubscribe(JSFunction callback);
@JS('miruPlayer.setFullscreen')
external JSPromise<JSBoolean> _setFullscreen(bool enabled);
@JS('miruPlayer.togglePip')
external JSPromise<JSBoolean> _togglePip();

class BrowserDisplay {
  JSFunction? _callback;
  bool get active => _active();
  bool get supportsPip => _supportsPip();
  void listen(void Function(bool) onChange) {
    dispose();
    _subscribe(_callback = onChange.toJS);
  }

  void dispose() {
    final callback = _callback;
    if (callback != null) _unsubscribe(callback);
    _callback = null;
  }

  Future<bool> setFullscreen(bool enabled) async =>
      (await _setFullscreen(enabled).toDart).toDart;
  Future<bool> togglePip() async => (await _togglePip().toDart).toDart;
}
