import 'package:shared_preferences/shared_preferences.dart';

const String _pendingKey = 'welcome.pending';

/// True on a fresh installation and on later starts until the person finishes
/// the welcome page. Existing installations already have saved preferences.
///
/// The answer is saved at once. A shared link opens its own page instead of
/// the welcome page, and other settings may be saved before the next start.
Future<bool> claimWelcome(SharedPreferences preferences) async {
  final saved = preferences.getBool(_pendingKey);
  if (saved != null) return saved;
  if (preferences.getKeys().isNotEmpty) return false;
  await preferences.setBool(_pendingKey, true);
  return true;
}

Future<void> finishWelcome() async {
  final preferences = await SharedPreferences.getInstance();
  if (preferences.getBool(_pendingKey) ?? false) {
    await preferences.setBool(_pendingKey, false);
  }
}
