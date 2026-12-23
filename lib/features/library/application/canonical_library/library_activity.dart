part of '../canonical_library_repository.dart';

/// The activity list and undo.
extension LibraryActivity on CanonicalLibraryRepository {
  Stream<List<LibraryActivityEvent>> watchActivity({int limit = 500}) {
    final trigger = database.customSelect(
      'SELECT 1',
      readsFrom: <ResultSetImplementation>{
        database.libraryOperationRecords,
        database.outboxDeliveryRecords,
      },
    );
    return database.trackReadStream(trigger.watch()).asyncMap((
      List<QueryRow> _,
    ) async {
      final List<LibraryOperationRecord> rows =
          await (database.select(database.libraryOperationRecords)
                ..where(
                  (LibraryOperationRecords table) =>
                      table.visibleInLog.equals(true),
                )
                ..orderBy(<OrderClauseGenerator<LibraryOperationRecords>>[
                  (LibraryOperationRecords table) =>
                      OrderingTerm.desc(table.occurredAtMs),
                ])
                ..limit(limit))
              .get();
      final List<LibraryActivityEvent> result = <LibraryActivityEvent>[];
      final deliveriesByOperation = <String, List<OutboxDeliveryRecord>>{};
      if (rows.isNotEmpty) {
        final deliveries =
            await (database.select(database.outboxDeliveryRecords)..where(
                  (table) => table.operationId.isIn(
                    rows.map((row) => row.operationId),
                  ),
                ))
                .get();
        for (final delivery in deliveries) {
          deliveriesByOperation
              .putIfAbsent(delivery.operationId, () => [])
              .add(delivery);
        }
      }
      for (final LibraryOperationRecord row in rows) {
        final deliveries =
            deliveriesByOperation[row.operationId] ??
            const <OutboxDeliveryRecord>[];
        result.add(_activityFromRow(row, deliveries));
      }
      return result;
    });
  }

  Future<LibraryUndoPreview> previewUndo(String operationId) async {
    await initialize();
    final LibraryOperationRecord operation =
        await (database.select(database.libraryOperationRecords)..where(
              (LibraryOperationRecords table) =>
                  table.operationId.equals(operationId),
            ))
            .getSingle();
    final CanonicalLibraryRecord? current =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(operation.localId),
            ))
            .getSingleOrNull();
    final Map<String, dynamic> expectedRevisions = _jsonMap(
      operation.resultingRevisionsJson,
    );
    final Map<String, dynamic> currentRevisions = _jsonMap(
      current?.fieldRevisionsJson,
    );
    final Set<String> safe = <String>{};
    final Set<String> blocked = <String>{};
    for (final String field in _jsonStringSet(operation.fieldsJson)) {
      if (_jsonEquivalent(expectedRevisions[field], currentRevisions[field])) {
        safe.add(field);
      } else {
        blocked.add(field);
      }
    }
    return LibraryUndoPreview(
      operationId: operation.operationId,
      title: operation.title,
      safeFields: safe,
      blockedFields: blocked,
      before: _jsonMap(operation.beforeJson),
      after: _jsonMap(operation.afterJson),
    );
  }

  Future<String> undo(String operationId, {Set<String>? fields}) async {
    await initialize();
    return database.transaction(() async {
      final LibraryOperationRecord operation =
          await (database.select(database.libraryOperationRecords)..where(
                (LibraryOperationRecords table) =>
                    table.operationId.equals(operationId),
              ))
              .getSingle();
      final CanonicalLibraryRecord current =
          await (database.select(database.canonicalLibraryRecords)..where(
                (CanonicalLibraryRecords table) =>
                    table.localId.equals(operation.localId),
              ))
              .getSingle();
      final Map<String, dynamic> expectedRevisions = _jsonMap(
        operation.resultingRevisionsJson,
      );
      final Map<String, dynamic> currentRevisions = _jsonMap(
        current.fieldRevisionsJson,
      );
      final Set<String> operationFields = _jsonStringSet(operation.fieldsJson);
      final Set<String> selected = fields == null
          ? operationFields
          : <String>{...fields};
      if (selected.isEmpty || !operationFields.containsAll(selected)) {
        throw StateError('Choose at least one field changed by this event.');
      }
      for (final String field in selected) {
        if (!_jsonEquivalent(
          expectedRevisions[field],
          currentRevisions[field],
        )) {
          throw StateError(
            'Cannot safely undo $field because it has a newer change.',
          );
        }
      }
      final Map<String, dynamic> before = _jsonMap(operation.beforeJson);
      final Object? rawBeforeState = before['state'];
      final UserMediaState? beforeState = rawBeforeState is Map
          ? UserMediaState.fromJson(Map<String, dynamic>.from(rawBeforeState))
          : null;
      final UserMediaState currentState = UserMediaState.fromJson(
        _jsonMap(current.canonicalStateJson),
      );
      final UserMediaState? visibleCurrent = current.inLibrary
          ? currentState
          : null;
      UserMediaState? next = visibleCurrent;
      final bool restoresMembership = selected.contains('membership');
      if (restoresMembership) {
        next = beforeState == null ? null : next ?? beforeState;
      }
      final Set<UserMediaField> restoredFields = selected
          .map(_fieldFromPersistedName)
          .whereType<UserMediaField>()
          .where((UserMediaField field) => field != UserMediaField.favorite)
          .toSet();
      if (next != null && beforeState != null && restoredFields.isNotEmpty) {
        next = next.apply(
          _patchFromState(beforeState, restoredFields),
          DateTime.now().toUtc(),
        );
      }
      if (next == null) {
        await (database.update(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(operation.localId),
            ))
            .write(
              CanonicalLibraryRecordsCompanion(
                inLibrary: const Value<bool>(false),
                tombstonedAtMs: Value<int>(
                  DateTime.now().toUtc().millisecondsSinceEpoch,
                ),
              ),
            );
      } else {
        await _upsertTrackingStateLocked(next);
      }

      final bool restoresFavorite = selected.contains(
        UserMediaField.favorite.name,
      );
      final bool favoriteAfterUndo = restoresFavorite
          ? before['favorite'] == true
          : current.favorite;
      if (restoresFavorite) {
        final MediaIdentity identity =
            next?.identity ?? beforeState?.identity ?? currentState.identity;
        final List<LocalMediaFavoriteState> favorites = await loadFavorites();
        final int favoriteIndex = favorites.indexWhere(
          (LocalMediaFavoriteState value) => value.identity.matches(identity),
        );
        final LocalMediaFavoriteState restoredFavorite =
            LocalMediaFavoriteState(
              identity: identity,
              favorite: favoriteAfterUndo,
              updatedAt: DateTime.now().toUtc(),
            );
        if (favoriteIndex < 0) {
          favorites.add(restoredFavorite);
        } else {
          favorites[favoriteIndex] = restoredFavorite;
        }
        await _writeBucketLocked(
          'tracking.favorites',
          favorites
              .map((LocalMediaFavoriteState value) => value.toJson())
              .toList(),
        );
        await _applyFavoritesLocked(favorites, await loadTrackingStates());
      }

      final DateTime now = DateTime.now().toUtc();
      final MediaIdentity identity =
          next?.identity ?? beforeState?.identity ?? currentState.identity;
      Set<UserMediaField> outboundFields = restoredFields;
      if (restoresMembership && next != null) {
        outboundFields = UserMediaField.values
            .where((UserMediaField field) => field != UserMediaField.favorite)
            .toSet();
      }
      UserMediaPatch patch = next == null
          ? UserMediaPatch(delete: true)
          : _patchFromState(next, outboundFields);
      if (restoresFavorite) {
        patch = patch.mergedWith(UserMediaPatch(favorite: favoriteAfterUndo));
      }
      final Set<TrackerSource> trackerTargets =
          _jsonStringSet(operation.targetsJson)
              .where(
                (String value) => TrackerSource.values.any(
                  (TrackerSource source) => source.name == value,
                ),
              )
              .map(TrackerSource.fromName)
              .toSet();
      final String undoOperationId = const Uuid().v7();
      if (trackerTargets.isNotEmpty &&
          (patch.delete || patch.fields.isNotEmpty)) {
        List<SyncJournalEntry> journal = await loadJournal();
        journal = _mergeJournalMutation(
          journal,
          SyncJournalEntry(
            operationId: undoOperationId,
            identity: identity,
            patch: patch,
            pendingTargets: trackerTargets,
            createdAt: now,
            updatedAt: now,
            mediaTitle: operation.title,
          ),
        );
        await _writeBucketLocked(
          'tracking.journal',
          journal.map((SyncJournalEntry value) => value.toJson()).toList(),
        );
      }
      return _appendOperationLocked(
        LibraryOperationDraft(
          operationId: undoOperationId,
          localId: operation.localId,
          originKind: LibraryOriginKind.undo,
          intent: LibraryMutationIntent.undo,
          fields: selected,
          before: <String, dynamic>{
            if (visibleCurrent != null) 'state': visibleCurrent.toJson(),
            if (restoresFavorite) 'favorite': current.favorite,
          },
          after: <String, dynamic>{
            if (next != null) 'state': next.toJson(),
            if (restoresFavorite) 'favorite': favoriteAfterUndo,
          },
          targets: _jsonStringSet(operation.targetsJson),
          occurredAt: now,
          title: operation.title,
          undoOf: operation.operationId,
        ),
      );
    });
  }

  LibraryActivityEvent _activityFromRow(
    LibraryOperationRecord row,
    List<OutboxDeliveryRecord> deliveries,
  ) => LibraryActivityEvent(
    operationId: row.operationId,
    localId: row.localId,
    deviceId: row.deviceId,
    originKind: LibraryOriginKind.values.firstWhere(
      (LibraryOriginKind value) => value.name == row.originKind,
      orElse: () => LibraryOriginKind.system,
    ),
    originId: row.originId,
    intent: LibraryMutationIntent.values.firstWhere(
      (LibraryMutationIntent value) => value.name == row.intent,
      orElse: () => LibraryMutationIntent.edit,
    ),
    fields: _jsonStringSet(row.fieldsJson),
    before: _jsonMap(row.beforeJson),
    after: _jsonMap(row.afterJson),
    // Rows written before Google Drive sync was removed still name it.
    targets: _jsonStringSet(
      row.targetsJson,
    ).difference(const {'drive', 'drive.playback'}),
    occurredAt: DateTime.fromMillisecondsSinceEpoch(
      row.occurredAtMs,
      isUtc: true,
    ),
    title: row.title,
    undoOf: row.undoOf,
    deliveryStates: <String, String>{
      for (final OutboxDeliveryRecord value in deliveries)
        value.target: value.state,
    },
    deliveryDetails: {
      for (final value in deliveries)
        value.target: LibraryDeliveryDetail(
          error: value.lastError,
          attempts: value.attempts,
          accountId: value.accountId,
          lastAttemptAt: value.lastAttemptAtMs == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  value.lastAttemptAtMs!,
                  isUtc: true,
                ),
          nextAttemptAt: value.nextAttemptAtMs == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  value.nextAttemptAtMs!,
                  isUtc: true,
                ),
        ),
    },
  );
}
