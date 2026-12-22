import '../../library/application/canonical_library_repository.dart';
import '../domain/tracker_models.dart';
import '../domain/tracking_sync_models.dart';
import 'tracking_sync_store.dart';

class CanonicalTrackingSyncStore
    implements
        TrackingSyncStore,
        AtomicTrackingSyncStore,
        ConcurrentJournalTrackingSyncStore,
        PresentationTrackingSyncStore,
        ReconciliationTrackingSyncStore,
        DeliveryTrackingSyncStore,
        ProviderHealthTrackingSyncStore,
        CompactDeliveryTrackingSyncStore,
        ObservedFieldsTrackingSyncStore,
        MigrationSafeModeTrackingSyncStore {
  CanonicalTrackingSyncStore({
    required CanonicalLibraryRepository repository,
    Map<TrackerSource, String> healthAccountIds = const {},
    this.authoritativeSource,
    this.catalogAuthoritative = false,
    SharedPreferencesTrackingSyncStore legacy =
        const SharedPreferencesTrackingSyncStore(),
  }) : _repository = repository,
       _healthAccountIds = Map.unmodifiable(healthAccountIds),
       _legacy = legacy;

  final CanonicalLibraryRepository _repository;

  /// The app always binds its persisted selection. Null is reserved for
  /// migration/reconciliation tools that explicitly work without a sync policy.
  final TrackerSource? authoritativeSource;
  final bool catalogAuthoritative;
  final Map<TrackerSource, String> _healthAccountIds;
  final SharedPreferencesTrackingSyncStore _legacy;
  Future<void>? _migration;
  bool _migrationSafeMode = false;

  Future<void> _ensureMigrated() => _migration ??= () async {
    await _migrate();
    if (!_migrationSafeMode && authoritativeSource != null) {
      await _repository.configureLibrarySource(authoritativeSource!);
      // Only saves space. The library does not wait for it, and a failed or
      // interrupted run starts again next time.
      _repository.compactMetadataQueue().ignore();
    }
  }();

  Future<void> _migrate() async {
    Future<void> recoverOldDeliveries() async {
      try {
        await _repository.recoverLegacyOperationDeliveries();
        await _repository.repairSyncConsistency();
        await _repository.retireLegacyDiagnosticConflicts();
        await _repository.recoverIndependentSyncBacklog();
      } on Object {
        // Recovery is best-effort. Existing journal entries are untouched by
        // a failed transaction and require provider read-back before writing.
      }
    }

    try {
      await _repository.initialize();
      if (await _repository.hasMigration('tracking.shared_preferences.v1')) {
        await recoverOldDeliveries();
        if (_repository.importsLegacyData) {
          await _legacy.clearMigratedData();
        }
        return;
      }
      if (!_repository.importsLegacyData) {
        await _repository.importTrackingData(
          states: const <UserMediaState>[],
          journal: const <SyncJournalEntry>[],
          favorites: const <LocalMediaFavoriteState>[],
          health: const <TrackerSource, TrackerProviderHealth>{},
        );
        await recoverOldDeliveries();
        return;
      }
      final List<UserMediaState> states = await _legacy.loadStates();
      final List<SyncJournalEntry> journal = await _legacy.loadJournal();
      final List<LocalMediaFavoriteState> favorites = await _legacy
          .loadFavorites();
      final Map<TrackerSource, TrackerProviderHealth> health = await _legacy
          .loadHealth();
      await _repository.importTrackingData(
        states: states,
        journal: journal,
        favorites: favorites,
        health: health,
      );
      await recoverOldDeliveries();
      await _legacy.clearMigratedData();
    } on Object {
      // The import transaction is rolled back by Drift. Keep all legacy keys
      // untouched and serve them read/write for this process, but expose safe
      // mode so the engine never reconciles or delivers against trackers.
      _migrationSafeMode = true;
    }
  }

  @override
  Future<bool> isInMigrationSafeMode() async {
    await _ensureMigrated();
    return _migrationSafeMode;
  }

  @override
  Future<List<UserMediaState>> loadStates() async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.loadStates();
    return _repository.loadTrackingStates();
  }

  @override
  Future<void> saveStates(List<UserMediaState> states) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.saveStates(states);
    await _repository.saveTrackingStates(states);
  }

  @override
  Future<List<SyncJournalEntry>> loadJournal() async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.loadJournal();
    return _repository.loadJournal();
  }

  @override
  Future<void> saveJournal(List<SyncJournalEntry> entries) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.saveJournal(entries);
    await _repository.saveJournal(entries);
  }

  @override
  Future<void> saveJournalChanges(
    List<SyncJournalEntry> before,
    List<SyncJournalEntry> after,
  ) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.saveJournal(after);
    await _repository.saveJournalChanges(before, after);
  }

  @override
  Future<void> enrichRemoteMetadata(List<UserMediaState> remote) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return;
    for (final state in remote) {
      await _repository.enrichPresentationMetadata(
        identity: state.identity,
        mediaItem: state.mediaItem,
      );
    }
  }

  @override
  Future<List<LocalMediaFavoriteState>> loadFavorites() async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.loadFavorites();
    return _repository.loadFavorites();
  }

  @override
  Future<void> saveFavorites(List<LocalMediaFavoriteState> favorites) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.saveFavorites(favorites);
    await _repository.saveFavorites(favorites);
  }

  @override
  Future<Map<TrackerSource, TrackerProviderHealth>> loadHealth() async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.loadHealth();
    return _repository.loadHealth(accountIds: _healthAccountIds);
  }

  @override
  Future<void> saveHealth(
    Map<TrackerSource, TrackerProviderHealth> health,
  ) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return _legacy.saveHealth(health);
    await _repository.saveHealth(health);
  }

  @override
  Future<void> saveProviderHealth(TrackerProviderHealth health) =>
      saveHealth({health.provider: health});

  @override
  Future<Set<UserMediaField>> unobservedDeliveryFields(
    SyncJournalEntry mutation,
    TrackerSource source,
    String accountId,
  ) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return mutation.patch.fields;
    return _repository.unobservedDeliveryFields(mutation, source, accountId);
  }

  @override
  Future<void> compactPendingDeliveries(
    TrackerSource source,
    String accountId,
  ) async {
    await _ensureMigrated();
    if (!_migrationSafeMode) {
      await _repository.compactPendingDeliveries(source, accountId);
    }
  }

  @override
  Future<void> commitMutation({
    String? operationId,
    required List<UserMediaState> states,
    required List<SyncJournalEntry> journal,
    required List<LocalMediaFavoriteState> favorites,
    required MediaIdentity identity,
    required UserMediaPatch patch,
    required Set<TrackerSource> targets,
    required DateTime occurredAt,
    String? mediaTitle,
    TrackingEpisodeCheckpoint? episodeCheckpoint,
  }) async {
    await _ensureMigrated();
    if (_migrationSafeMode) {
      await _legacy.saveStates(states);
      await _legacy.saveFavorites(favorites);
      await _legacy.saveJournal(journal);
      return;
    }
    await _repository.commitTrackingMutation(
      operationId: operationId,
      states: states,
      journal: journal,
      favorites: favorites,
      identity: identity,
      patch: patch,
      targets: targets,
      occurredAt: occurredAt,
      mediaTitle: mediaTitle,
      episodeCheckpoint: episodeCheckpoint,
    );
  }

  @override
  Future<ProviderReconciliationResult> reconcileProviderSnapshot({
    required TrackerSource source,
    required String accountId,
    required String mediaKind,
    required List<UserMediaState> remote,
    required List<SyncJournalEntry> journal,
    required Set<TrackerSource> propagationTargets,
    required bool completeSnapshot,
    Map<TrackerSource, String> propagationAccountIds =
        const <TrackerSource, String>{},
  }) async {
    await _ensureMigrated();
    if (_migrationSafeMode) {
      return ProviderReconciliationResult(
        states: await _legacy.loadStates(),
        journal: await _legacy.loadJournal(),
      );
    }
    return _repository.reconcileProviderSnapshot(
      source: source,
      accountId: accountId,
      mediaKind: mediaKind,
      remote: remote,
      journal: journal,
      propagationTargets: propagationTargets,
      completeSnapshot: completeSnapshot,
      propagationAccountIds: propagationAccountIds,
      authoritativeSource: authoritativeSource,
      catalogAuthoritative: catalogAuthoritative,
    );
  }

  @override
  Future<void> updateTrackerDelivery({
    String? operationId,
    String? accountId,
    required MediaIdentity identity,
    required TrackerSource target,
    required String state,
    String? error,
    DateTime? nextAttemptAt,
  }) async {
    await _ensureMigrated();
    if (_migrationSafeMode) return;
    await _repository.updateTrackerDelivery(
      operationId: operationId,
      accountId: accountId,
      identity: identity,
      target: target,
      state: state,
      error: error,
      nextAttemptAt: nextAttemptAt,
    );
  }
}
