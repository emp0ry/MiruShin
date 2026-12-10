import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const addonDisplayPriorityKey = 'addons.displayPriority.v1';

final addonDisplayPriorityProvider = FutureProvider<List<String>>((ref) async {
  final preferences = await SharedPreferences.getInstance();
  return preferences.getStringList(addonDisplayPriorityKey) ?? const [];
});

List<T> orderAddonEntries<T>(Map<String, T> entries, List<String> priority) {
  return [
    for (final key in {...priority, ...entries.keys})
      if (entries[key] case final T entry) entry,
  ];
}
