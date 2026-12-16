import 'dart:js_interop';

@JS('miruReceiveLinks')
external JSFunction? get _receiveLinks;

void registerBrowserLinks(void Function(String) accept) {
  _receiveLinks?.callAsFunction(null, accept.toJS);
}
