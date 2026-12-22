import 'package:flutter/foundation.dart';

enum LibraryStorageIssue {
  /// The browser dropped a write. Later changes stay in memory only.
  unsaved,

  /// The database file cannot be read completely. The next start repairs it.
  damaged,

  /// A repair is running.
  repairing,

  /// A repair could not read everything.
  partlyRepaired,
}

final libraryStorageIssue = ValueNotifier<LibraryStorageIssue?>(null);

/// Errors arrive from a database worker as text, without a stable type.
bool isDamagedDatabaseError(Object error) {
  final text = error.toString();
  return text.contains('database disk image is malformed') ||
      text.contains('file is not a database') ||
      text.contains('malformed database schema');
}
