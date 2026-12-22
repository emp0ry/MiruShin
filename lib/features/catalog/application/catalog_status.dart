import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3/common.dart' show SqliteException;

import '../../library/data/library_storage_issue.dart';
import 'catalog_mode.dart';

class CatalogOfflineNotice {
  const CatalogOfflineNotice({
    required this.mode,
    required this.sourceName,
    required this.operation,
    required this.usingCache,
    required this.occurredAt,
    this.detail,
    this.fallbackSourceName,
    this.isLocalFailure = false,
    this.storageIssue,
  });

  final CatalogMode mode;
  final String sourceName;
  final String operation;
  final bool usingCache;
  final DateTime occurredAt;
  final String? detail;
  final String? fallbackSourceName;
  final bool isLocalFailure;
  final LibraryStorageIssue? storageIssue;

  bool get isAniList => sourceName == 'AniList';

  String get titleKey => switch (storageIssue) {
    LibraryStorageIssue.unsaved => 'Changes are not being saved',
    LibraryStorageIssue.damaged => 'Library storage is damaged',
    LibraryStorageIssue.repairing => 'Repairing your library',
    LibraryStorageIssue.partlyRepaired => 'Library repaired',
    null when isLocalFailure => 'Library sync needs attention',
    null => '{source} is temporarily unavailable',
  };

  String get messageKey {
    switch (storageIssue) {
      case LibraryStorageIssue.unsaved:
        return 'The browser interrupted saving. Reload MiruShin to continue from the last saved state.';
      case LibraryStorageIssue.damaged:
        return 'Reload MiruShin to repair it. Everything that can still be read will be kept.';
      case LibraryStorageIssue.repairing:
        return 'Keep MiruShin open. A large library can take a few minutes.';
      case LibraryStorageIssue.partlyRepaired:
        return 'Some saved data could not be read. Your lists will return from connected services after syncing.';
      case null:
        break;
    }
    if (isLocalFailure) {
      return 'Your saved library is available. The latest changes could not sync.';
    }
    if (fallbackSourceName != null) {
      return 'MiruShin is temporarily using {fallback} while {source} is unavailable.';
    }
    return usingCache
        ? 'Showing your saved data. Try again later for updates.'
        : 'There is no saved copy of this page yet. Try again later.';
  }

  String get title => titleKey.replaceAll('{source}', sourceName);
  String get message => messageKey
      .replaceAll('{fallback}', fallbackSourceName ?? '')
      .replaceAll('{source}', sourceName);
}

final libraryStorageIssueProvider = Provider<LibraryStorageIssue?>((ref) {
  libraryStorageIssue.addListener(ref.invalidateSelf);
  ref.onDispose(() => libraryStorageIssue.removeListener(ref.invalidateSelf));
  return libraryStorageIssue.value;
});

final catalogOfflineNoticeProvider =
    NotifierProvider<CatalogOfflineNoticeController, CatalogOfflineNotice?>(
      CatalogOfflineNoticeController.new,
    );

final libraryOfflineNoticeProvider =
    NotifierProvider<CatalogOfflineNoticeController, CatalogOfflineNotice?>(
      CatalogOfflineNoticeController.new,
    );

class CatalogOfflineNoticeController extends Notifier<CatalogOfflineNotice?> {
  final Set<CatalogMode> _dismissedUntilOnline = <CatalogMode>{};

  @override
  CatalogOfflineNotice? build() => null;

  void clearIfMode(CatalogMode mode) {
    _dismissedUntilOnline.remove(mode);
    if (state?.mode == mode) {
      state = null;
    }
  }

  void show(CatalogOfflineNotice notice) {
    if (_dismissedUntilOnline.contains(notice.mode)) return;
    state = notice;
  }

  void dismiss(CatalogOfflineNotice notice) {
    if (!identical(state, notice)) return;
    _dismissedUntilOnline.add(notice.mode);
    state = null;
  }
}

void markCatalogOnline(Ref ref, CatalogMode mode) {
  ref.read(catalogOfflineNoticeProvider.notifier).clearIfMode(mode);
}

void markCatalogOffline(
  Ref ref, {
  required CatalogMode mode,
  required String sourceName,
  required String operation,
  required bool usingCache,
  Object? error,
  String? fallbackSourceName,
  bool localProcessingFailure = false,
  NotifierProvider<CatalogOfflineNoticeController, CatalogOfflineNotice?>?
  noticeProvider,
}) {
  ref
      .read((noticeProvider ?? catalogOfflineNoticeProvider).notifier)
      .show(
        CatalogOfflineNotice(
          mode: mode,
          sourceName: sourceName,
          operation: operation,
          usingCache: usingCache,
          occurredAt: DateTime.now(),
          detail: _friendlyError(error),
          fallbackSourceName: fallbackSourceName,
          isLocalFailure: localProcessingFailure || error is SqliteException,
        ),
      );
}

String? _friendlyError(Object? error) {
  if (error == null) return null;
  if (error is SqliteException) {
    return 'Local library database error (${error.extendedResultCode}). Please retry sync.';
  }
  final String raw = error.toString();
  // A database worker sends its errors as text, including the SQL statement.
  final sqlite = RegExp(r'SqliteException\((\d+)\)').firstMatch(raw);
  if (sqlite != null) {
    return 'Local library database error (${sqlite[1]}). Please retry sync.';
  }
  if (raw.trim().isEmpty) return null;
  if (raw.contains('SocketException') || raw.contains('Connection')) {
    return 'Network connection failed.';
  }
  if (raw.contains('timed out') || raw.contains('TimeoutException')) {
    return 'Request timed out.';
  }
  if (raw.contains('429')) {
    return 'Too many requests were sent. Please wait a bit and try again.';
  }
  if (raw.contains('403')) {
    return 'AniList may be temporarily blocking API requests.';
  }
  if (raw.contains('500') || raw.contains('502') || raw.contains('503')) {
    return 'Service is temporarily unavailable.';
  }
  final String trimmed = raw.replaceAll('StateError: ', '').trim();
  return trimmed.length > 150 ? '${trimmed.substring(0, 150)}…' : trimmed;
}
