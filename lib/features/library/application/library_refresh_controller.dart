import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../catalog/application/catalog_mode.dart';
import '../../catalog/application/catalog_status.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';

final libraryRefreshControllerProvider = Provider<LibraryRefreshController>((
  ref,
) {
  final sync = ref.watch(trackerSyncCoordinatorProvider);
  return LibraryRefreshController((kind, force, onPriorityReady) async {
    final snapshot = await sync.refreshSelectedLibrary(
      mediaKind: kind,
      force: force,
      onPriorityReady: onPriorityReady,
    );
    // A successful manga read does not settle an outage for the anime list.
    if (ref.mounted && kind == 'anime') {
      final notice = ref.read(libraryOfflineNoticeProvider.notifier);
      if (snapshot.catalogOutage != null) {
        markCatalogOffline(
          ref,
          noticeProvider: libraryOfflineNoticeProvider,
          mode: CatalogMode.anilist,
          sourceName: 'AniList',
          operation: 'library',
          usingCache: snapshot.folders.isNotEmpty,
          error: snapshot.catalogOutage,
        );
      } else if (!snapshot.fromCache ||
          snapshot.refreshIssue == TrackerLibraryRefreshIssue.accountApproval ||
          snapshot.refreshIssue == TrackerLibraryRefreshIssue.authentication ||
          snapshot.refreshIssue == TrackerLibraryRefreshIssue.noSource) {
        notice.clearIfMode(CatalogMode.anilist);
      }
    }
    return snapshot;
  });
});

/// Shared by gestures and lifecycle refreshes. The provider
/// is scoped to the coordinator's account, selected source and sync mode.
class LibraryRefreshController {
  LibraryRefreshController(
    this._fetch, {
    DateTime Function()? now,
    this.waitTimeout = const Duration(seconds: 30),
  }) : _now = now ?? DateTime.now;
  final Future<TrackerLibrarySnapshot> Function(String, bool, void Function())
  _fetch;
  final DateTime Function() _now;
  final Duration waitTimeout;
  final _inFlight = <String, LibraryRefreshRequest>{};
  final Map<String, DateTime> _completed = {};

  LibraryRefreshRequest refresh(String kind) =>
      _getOrStart(kind, force: true, manual: true)!;

  Future<void> refreshInBackground(String kind, {required bool force}) async {
    await _getOrStart(kind, force: force)?.result;
  }

  LibraryRefreshRequest? _getOrStart(
    String kind, {
    required bool force,
    bool manual = false,
  }) {
    final running = _inFlight[kind];
    // A pull after the active lists have loaded needs a new catalog read.
    // Coalesce gestures before that point, including while the new read queues.
    if (running != null &&
        (!manual || (running._force && !running._priority.isCompleted))) {
      return running;
    }
    final completed = _completed[kind];
    if (!force &&
        completed != null &&
        _now().difference(completed) < const Duration(minutes: 1)) {
      return null;
    }

    final priority = Completer<bool>();
    late final LibraryRefreshRequest operation;
    final result = Future<TrackerLibraryRefreshIssue?>.microtask(() async {
      try {
        if (running != null) await running.result;
        final result = await _fetch(kind, force, () {
          if (!priority.isCompleted) priority.complete(true);
        });
        if (!result.fromCache) {
          _completed[kind] = _now();
        }
        return result.fromCache
            ? result.refreshIssue ?? TrackerLibraryRefreshIssue.unavailable
            : null;
      } on Object {
        return TrackerLibraryRefreshIssue.unavailable;
      } finally {
        if (!priority.isCompleted) priority.complete(false);
        if (identical(_inFlight[kind], operation)) _inFlight.remove(kind);
      }
    });
    operation = LibraryRefreshRequest._(priority, result, waitTimeout, force);
    _inFlight[kind] = operation;
    return operation;
  }
}

class LibraryRefreshRequest {
  const LibraryRefreshRequest._(
    this._priority,
    this.result,
    this._waitTimeout,
    this._force,
  );

  final Completer<bool> _priority;
  Future<bool> get priorityReady => _priority.future;
  final Future<TrackerLibraryRefreshIssue?> result;
  final Duration _waitTimeout;
  final bool _force;

  /// Releases the pull indicator when the active lists are ready. The complete
  /// catalog read can finish in the background.
  Future<bool> waitForForeground() => priorityReady
      .then((_) => true)
      .timeout(_waitTimeout, onTimeout: () => false);
}
