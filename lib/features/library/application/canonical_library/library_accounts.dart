part of '../canonical_library_repository.dart';

/// Connected accounts and the source of the library.
extension LibraryAccounts on CanonicalLibraryRepository {
  Future<List<ProviderAccountPreview>> pendingAccountPreviews() async {
    await initialize();
    final List<SyncCursorRecord> rows =
        await (database.select(database.syncCursorRecords)..where(
              (SyncCursorRecords table) =>
                  table.scope.like('provider-account:%') &
                  table.cursor.equals('pending'),
            ))
            .get();
    if (rows.isEmpty) return const <ProviderAccountPreview>[];
    final List<UserMediaState> localStates = await loadTrackingStates();
    final List<ProviderAccountPreview> previews = <ProviderAccountPreview>[];
    for (final SyncCursorRecord row in rows) {
      final List<String> parts = row.scope.split(':');
      final String provider = parts.length > 1 ? parts[1] : 'unknown';
      final String accountId = parts.length > 2
          ? parts.sublist(2).join(':')
          : 'unknown';
      final Map<String, dynamic> metadata = _jsonMap(row.metadataJson);
      final List<ProviderSnapshotRecord> snapshots =
          await (database.select(database.providerSnapshotRecords)..where(
                (ProviderSnapshotRecords table) =>
                    table.provider.equals(provider) &
                    table.accountId.equals(accountId) &
                    table.completeSnapshot.equals(true),
              ))
              .get();
      final List<ProviderAccountPreviewEntry> entries =
          <ProviderAccountPreviewEntry>[];
      for (final ProviderSnapshotRecord snapshot in snapshots) {
        try {
          final UserMediaState remote = UserMediaState.fromJson(
            _jsonMap(snapshot.normalizedJson),
          );
          UserMediaState? local;
          for (final UserMediaState candidate in localStates) {
            if (candidate.identity.localId == snapshot.localId ||
                candidate.identity.matches(remote.identity)) {
              local = candidate;
              break;
            }
          }
          final bool unchanged =
              local != null &&
              local.status == remote.status &&
              local.progress == remote.progress &&
              local.progressVolumes == remote.progressVolumes &&
              local.repeat == remote.repeat &&
              local.score == remote.score &&
              local.notes == remote.notes;
          entries.add(
            ProviderAccountPreviewEntry(
              localId: snapshot.localId,
              mediaKind: remote.identity.mediaKind,
              title: remote.mediaItem.title,
              changeKind: local == null
                  ? 'new'
                  : unchanged
                  ? 'unchanged'
                  : 'different',
              remoteStatus: remote.status.name,
              remoteProgress: remote.progress,
              remoteScore: remote.score,
              localStatus: local?.status.name,
              localProgress: local?.progress,
              localScore: local?.score,
            ),
          );
        } on Object {
          // Keep a corrupt provider row isolated from the rest of the preview.
        }
      }
      entries.sort(
        (
          ProviderAccountPreviewEntry first,
          ProviderAccountPreviewEntry second,
        ) => first.title.toLowerCase().compareTo(second.title.toLowerCase()),
      );
      previews.add(
        ProviderAccountPreview(
          provider: provider,
          accountId: accountId,
          entryCount:
              (metadata['entryCount'] as num?)?.toInt() ?? entries.length,
          localEntryCount: (metadata['localEntryCount'] as num?)?.toInt() ?? 0,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            row.updatedAtMs,
            isUtc: true,
          ),
          entries: entries,
        ),
      );
    }
    return previews;
  }

  Future<void> approveProviderAccount({
    required String provider,
    required String accountId,
  }) async {
    await initialize();
    final String scope = 'provider-account:$provider:$accountId';
    final SyncCursorRecord? existing =
        await (database.select(database.syncCursorRecords)
              ..where((SyncCursorRecords table) => table.scope.equals(scope)))
            .getSingleOrNull();
    final Map<String, dynamic> metadata = _jsonMap(existing?.metadataJson)
      ..['initialImport'] = true
      ..['approvedAt'] = DateTime.now().toUtc().toIso8601String();
    await database
        .into(database.syncCursorRecords)
        .insertOnConflictUpdate(
          SyncCursorRecordsCompanion.insert(
            scope: scope,
            cursor: 'approved',
            metadataJson: Value<String>(jsonEncode(metadata)),
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
  }

  Future<void> rejectProviderAccount({
    required String provider,
    required String accountId,
  }) async {
    await initialize();
    final String scope = 'provider-account:$provider:$accountId';
    final SyncCursorRecord? existing =
        await (database.select(database.syncCursorRecords)
              ..where((SyncCursorRecords table) => table.scope.equals(scope)))
            .getSingleOrNull();
    final Map<String, dynamic> metadata = _jsonMap(existing?.metadataJson)
      ..['rejectedAt'] = DateTime.now().toUtc().toIso8601String();
    await database
        .into(database.syncCursorRecords)
        .insertOnConflictUpdate(
          SyncCursorRecordsCompanion.insert(
            scope: scope,
            cursor: 'rejected',
            metadataJson: Value<String>(jsonEncode(metadata)),
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
  }

  /// Changing the inbound catalog retires its predecessors' unresolved
  /// proposals/queued imports, not the user's canonical data or audit history.
  Future<void> configureLibrarySource(TrackerSource source) async {
    await initialize();
    await database.transaction(() async {
      const scope = 'sync:library-source';
      final previous = await (database.select(
        database.syncCursorRecords,
      )..where((table) => table.scope.equals(scope))).getSingleOrNull();
      if (previous?.cursor == source.name) return;
      final conflicts = await (database.select(
        database.libraryConflictRecords,
      )..where((table) => table.state.equals('open'))).get();
      for (final conflict in conflicts) {
        final provider = _jsonMap(conflict.incomingValueJson)['provider'];
        if (provider is String &&
            provider != source.name &&
            conflict.fieldName != 'identity') {
          await _markConflictResolvedLocked(conflict.conflictId);
        }
      }
      final foreignImports = await (database.select(
        database.libraryOperationRecords,
      )..where((table) => table.originKind.equals('provider'))).get();
      final retired = foreignImports
          .where((op) => op.originId?.split(':').first != source.name)
          .map((op) => op.operationId)
          .toSet();
      final journal = await loadJournal();
      for (final job in journal.where(
        (job) => retired.contains(job.operationId),
      )) {
        await (database.update(database.outboxDeliveryRecords)..where(
              (table) =>
                  table.operationId.equals(job.operationId!) &
                  table.target.isIn(
                    TrackerSource.values.map((source) => source.name),
                  ) &
                  table.state.isNotIn([
                    'confirmed',
                    'unsupported',
                    'superseded',
                  ]),
            ))
            .write(
              const OutboxDeliveryRecordsCompanion(
                state: Value('superseded'),
                lastError: Value(
                  'This catalog is now an outgoing mirror, not a library source.',
                ),
              ),
            );
      }
      await _writeBucketLocked(
        'tracking.journal',
        journal
            .where((job) => !retired.contains(job.operationId))
            .map((job) => job.toJson())
            .toList(),
      );
      await database
          .into(database.syncCursorRecords)
          .insertOnConflictUpdate(
            SyncCursorRecordsCompanion.insert(
              scope: scope,
              cursor: source.name,
              updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
    });
  }

  // Favorites and playback checkpoints can exist before a title ever joins
  // the list. Neither is a local deletion or a competing list edit.
  bool _isHiddenPreference(CanonicalLibraryRecord row) {
    if (row.inLibrary || row.tombstonedAtMs != null) return false;
    final fields = _jsonMap(row.fieldRevisionsJson).keys;
    return fields.isNotEmpty &&
        fields.every(
          (key) => key == 'favorite' || _isPlaybackRevisionField(key),
        );
  }

  Future<bool> _canImportIntoEmptyWorkspace(String accountScope) async {
    // Called only when no active tracking states were found. Keep tombstones
    // and unknown history protected even when the visible count is zero.
    final rows = await database.select(database.canonicalLibraryRecords).get();
    if (!rows.every(_isHiddenPreference)) return false;
    final previousAccount =
        await (database.select(database.syncCursorRecords)
              ..where(
                (table) =>
                    table.scope.like('provider-account:%') &
                    table.scope.isNotValue(accountScope) &
                    table.cursor.equals('approved'),
              )
              ..limit(1))
            .getSingleOrNull();
    return previousAccount == null;
  }
}

bool _isPlaybackRevisionField(String key) =>
    key == 'episodeProgress' ||
    key.startsWith('episodeProgress:') ||
    key == 'streamPreference';
