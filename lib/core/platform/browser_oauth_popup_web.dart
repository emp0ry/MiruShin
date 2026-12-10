import 'package:web/web.dart' as web;

/// Reserves a tab during a user gesture so it can be navigated after an
/// asynchronous authorization request.
({bool Function(Uri) navigate, void Function() close})?
reserveBrowserOAuthPopup() {
  final web.Window? opened;
  try {
    opened = web.window.open('about:blank', '_blank');
    opened?.opener = null;
  } catch (_) {
    return null;
  }
  final tab = opened;
  if (tab == null) return null;
  return (
    navigate: (uri) {
      if (tab.closed) return false;
      try {
        tab.location.replace(uri.toString());
        return true;
      } catch (_) {
        tab.close();
        return false;
      }
    },
    close: () => tab.close(),
  );
}
