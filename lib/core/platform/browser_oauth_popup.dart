import 'browser_oauth_popup_stub.dart'
    if (dart.library.js_interop) 'browser_oauth_popup_web.dart'
    as platform;

export 'browser_oauth_popup_stub.dart'
    if (dart.library.js_interop) 'browser_oauth_popup_web.dart'
    show reserveBrowserOAuthPopup;

bool openBrowserOAuthPopup(Uri uri) =>
    platform.reserveBrowserOAuthPopup()?.navigate(uri) ?? false;
