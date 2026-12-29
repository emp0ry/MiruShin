import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:shared_preferences/shared_preferences.dart';

import '../../app/localization/app_localizations.dart';
import '../../core/security/app_secure_storage.dart';
import '../../core/utils/settings_preferences.dart';
import '../settings/data/workspace_preferences_store.dart';
import '../tracking/data/anilist_api_client.dart';
import 'airing_notification_scheduler.dart';
import 'inbox_event.dart';

String inboxSelectionKey(int id) => 'anilist.inboxAlerts.$id';
String inboxCursorKey(int id) => 'anilist.inboxCursor.$id';

/// Called by the background engine only. The visible app uses its own session
/// and the same delivery logic below, never a second cached copy of the token.
Future<String> refreshSavedInbox({
  AppSecureStorage storage = const AppSecureStorage(),
  AniListApiClient Function(String)? createClient,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsPreferences(prefs);
  final viewer = settings.readAniListViewerId();
  if (viewer == null) return 'disabled';
  final selected = InboxEvent.alerts(
    prefs.getStringList(inboxSelectionKey(viewer)) ?? const [],
  );
  if (selected.isEmpty ||
      await AiringNotificationScheduler.iosAccess() !=
          NotificationAccess.allowed) {
    return 'disabled';
  }
  final expiry = await storage.readAniListExpiresAt();
  final token = await storage.readAniListAccessToken();
  // A locked keychain can temporarily prevent a read. Leave the cursor alone.
  if (token == null || token.trim().isEmpty || expiry == null) return 'retry';
  if (!expiry.isAfter(DateTime.now())) return 'disabled';
  final language =
      WorkspacePreferencesStore(
            prefs,
          ).read('anilist:$viewer', SettingsPreferences.appLanguageKey)
          as String? ??
      settings.readAppLanguage();
  final locale = language == null
      ? PlatformDispatcher.instance.locale
      : Locale(language.split('-').first);
  final strings = await AppLocalizations.load(locale);
  final ok = await checkInboxEvents(
    prefs: prefs,
    viewer: viewer,
    selected: selected,
    client:
        createClient?.call(token) ??
        AniListApiClient(accessToken: token, retryTimeoutReads: false),
    active: () =>
        settings.readAniListViewerId() == viewer &&
        expiry.isAfter(DateTime.now()),
    translate: strings.t,
  );
  return ok ? 'success' : 'retry';
}

Future<bool> checkInboxEvents({
  required SharedPreferences prefs,
  required int viewer,
  required Set<InboxEvent> selected,
  required AniListApiClient client,
  required bool Function() active,
  required String Function(String) translate,
}) async {
  if (!active()) return false;
  final key = inboxCursorKey(viewer);
  final last = prefs.getInt(key);
  if (last == null) {
    return prefs.setInt(key, DateTime.now().millisecondsSinceEpoch ~/ 1000);
  }
  final items = await client
      .notificationAlerts(viewer, selected.map((event) => event.code).toList())
      .timeout(const Duration(seconds: 15));
  if (!active() || prefs.getInt(key) != last) return false;
  final matches = recentInboxEvents(items, selected, last);
  if (matches.isEmpty) return true;
  final shown = await AiringNotificationScheduler.showInbox(
    translate(
      matches.length == 1 ? matches.single.label : 'New AniList notifications',
    ),
  );
  if (!shown || !active() || prefs.getInt(key) != last) return false;
  final latest = items
      .where((item) => matches.any((event) => event.code == item['type']))
      .map((item) => item['createdAt'])
      .whereType<int>()
      .reduce((a, b) => a > b ? a : b);
  return prefs.setInt(key, latest);
}

Set<InboxEvent> recentInboxEvents(
  List<Map<String, dynamic>> items,
  Set<InboxEvent> selected,
  int last,
) {
  final codes = <String>{
    for (final item in items)
      if (item['createdAt'] is int &&
          (item['createdAt'] as int) > last &&
          item['type'] is String)
        item['type'] as String,
  };
  return InboxEvent.alerts(codes).intersection(selected);
}
