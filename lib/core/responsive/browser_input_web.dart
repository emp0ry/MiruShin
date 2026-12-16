import 'dart:js_interop';

@JS('mirushinPhone')
external bool? get _phone;
@JS('mirushinTouch')
external bool? get _touch;

final bool browserPhone = _phone == true;
final bool browserTouch = _touch == true;
