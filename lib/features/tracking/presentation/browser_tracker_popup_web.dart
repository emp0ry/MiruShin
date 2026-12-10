import 'package:web/web.dart' as web;

bool openTrackerPopup(Uri uri) {
  // Open a blank tab first so popup blocking is detectable. Sever the opener
  // before navigating away from the app.
  final tab = web.window.open('about:blank', '_blank');
  if (tab == null) return false;
  tab.opener = null;
  tab.location.replace(uri.toString());
  return true;
}
