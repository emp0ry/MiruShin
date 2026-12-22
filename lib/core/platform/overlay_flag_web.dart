import 'package:web/web.dart' as web;

/// The analytics question on the hosted page hides while this is set.
void setOverlayFlag({required bool open}) =>
    web.document.documentElement?.toggleAttribute('data-miru-overlay', open);
