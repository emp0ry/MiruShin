export 'legacy_js_runtime_disabled.dart'
    if (dart.library.js_interop) 'legacy_js_runtime_web.dart'
    if (dart.library.io) 'legacy_js_runtime_io.dart';
