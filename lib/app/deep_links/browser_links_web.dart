import 'dart:js_interop';

@JS('miruReceiveLinks')
external JSFunction? get _receiveLinks;

void registerBrowserLinks(void Function(String) accept) {
  _receiveLinks?.callAsFunction(null, accept.toJS);
}

@JS('window.history.go')
external void _moveBrowserHistory(int delta);

void moveBrowserHistory(int delta) => _moveBrowserHistory(delta);
