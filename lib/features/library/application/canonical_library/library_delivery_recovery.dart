part of '../canonical_library_repository.dart';

/// Finds deliveries that were lost, repeated or left by older versions.
extension LibraryDeliveryRecovery on CanonicalLibraryRepository {
  Future<void> compactPendingDeliveries(
    TrackerSource source,
    String accountId,
  ) async {
    await initialize();
    await database.transaction(() async {
      final journal = await loadJournal();
      final localIds = <int, String>{};
      for (int i = 0; i < journal.length; i++) {
        if (!journal[i].tracks(source)) continue;
        final id = await _localIdForIdentityLocked(journal[i].identity);
        if (id != null) localIds[i] = id;
      }
      if (localIds.isEmpty) return;
      final rows =
          await (database.select(database.canonicalLibraryRecords)..where(
                (table) =>
                    table.inLibrary.equals(true) &
                    table.localId.isIn(localIds.values.toSet()),
              ))
              .get();
      final states = {
        for (final state in await _decodeTrackingRows(rows))
          state.identity.localId: state,
      };
      final blocked = await unresolvedProviderDeliveryBlocks({
        source: accountId,
      });
      final conflicts = await unresolvedConflictLocalOperationIds();
      final groups = <String, int>{};
      for (int i = 0; i < journal.length; i++) {
        final job = journal[i];
        final id = localIds[i];
        if (id == null || !job.tracks(source)) continue;
        if (job.patch.delete ||
            job.patch.touches(UserMediaField.favorite) ||
            job.awaitingRemoteTargets.contains(source) ||
            job.readbackBeforeWrite ||
            job.operationId == null ||
            conflicts.contains(job.operationId) ||
            blocked.contains((id, source)) ||
            (job.targetAccountIds[source] != null &&
                job.targetAccountIds[source] != accountId)) {
          groups.remove(id);
          continue;
        }
        final previous = groups[id];
        final state = states[id];
        if (previous != null && state != null) {
          final old = journal[previous];
          final patch = _patchFromState(state, {
            ...old.patch.fields,
            ...job.patch.fields,
          });
          journal[i] = SyncJournalEntry.fromJson({
            ...job.toJson(),
            'patch': patch.toJson(),
          });
          journal[previous] = old.deliveredTo(source).confirmedBy(source);
          await (database.update(database.outboxDeliveryRecords)..where(
                (table) =>
                    table.operationId.equals(old.operationId!) &
                    table.target.equals(source.name) &
                    (table.accountId.equals(accountId) |
                        table.accountId.isNull()) &
                    table.state.isNotValue('confirmed'),
              ))
              .write(
                const OutboxDeliveryRecordsCompanion(
                  state: Value('superseded'),
                  lastError: Value(
                    'Combined into the newest queued edit for this title.',
                  ),
                ),
              );
        }
        groups[id] = i;
      }
      await _writeBucketLocked(
        'tracking.journal',
        journal
            .where((job) => !job.isSettled)
            .map((job) => job.toJson())
            .toList(),
      );
    });
  }

  /// Rebuild missing transport jobs only from durable operations and current
  /// field revisions. Obsolete values are never replayed merely to clear a log.
  Future<void> recoverIndependentSyncBacklog() async {
    await initialize();
    if (await hasMigration('sync.independent.v3')) return;
    await database.transaction(() async {
      final journal = await loadJournal();
      final claimed = journal
          .map((job) => job.operationId)
          .whereType<String>()
          .toSet();
      final history = await database
          .select(database.libraryOperationRecords)
          .get();
      final byId = {for (final op in history) op.operationId: op};
      Object? normalize(Object? value) {
        if (value is List) return value.map(normalize).toList();
        if (value is! Map) return value;
        final leaf = Map<String, dynamic>.from(value);
        if (leaf['origin'] != 'provider' ||
            leaf.containsKey('editTimeVerified')) {
          return leaf;
        }
        final op = byId[leaf['operationId']];
        final after = _jsonMap(op?.afterJson)['state'];
        final provider = op?.originId?.split(':').first;
        final providers = after is Map ? after['providerStates'] : null;
        final data = providers is Map ? providers[provider] : null;
        final time = data is Map
            ? DateTime.tryParse('${data['updatedAt'] ?? ''}')
            : null;
        leaf['occurredAtMs'] = time?.toUtc().millisecondsSinceEpoch ?? 0;
        leaf['editTimeVerified'] = time != null;
        return leaf;
      }

      for (final op in history) {
        final before = _jsonMap(
          op.baseRevisionsJson,
        ).map((key, value) => MapEntry(key, normalize(value)));
        final after = _jsonMap(
          op.resultingRevisionsJson,
        ).map((key, value) => MapEntry(key, normalize(value)));
        if (!_jsonEquivalent(before, _jsonMap(op.baseRevisionsJson)) ||
            !_jsonEquivalent(after, _jsonMap(op.resultingRevisionsJson))) {
          await (database.update(
            database.libraryOperationRecords,
          )..where((table) => table.operationId.equals(op.operationId))).write(
            LibraryOperationRecordsCompanion(
              baseRevisionsJson: Value(jsonEncode(before)),
              resultingRevisionsJson: Value(jsonEncode(after)),
            ),
          );
        }
      }
      final rows = await database
          .select(database.canonicalLibraryRecords)
          .get();
      for (final row in rows) {
        final revisions = _jsonMap(
          row.fieldRevisionsJson,
        ).map((key, value) => MapEntry(key, normalize(value)));
        if (!_jsonEquivalent(revisions, _jsonMap(row.fieldRevisionsJson))) {
          await (database.update(
            database.canonicalLibraryRecords,
          )..where((table) => table.localId.equals(row.localId))).write(
            CanonicalLibraryRecordsCompanion(
              fieldRevisionsJson: Value(jsonEncode(revisions)),
            ),
          );
        }
      }
      final byLocal = {
        for (final row
            in await database.select(database.canonicalLibraryRecords).get())
          row.localId: row,
      };
      final pending =
          await (database.select(database.outboxDeliveryRecords)..where(
                (table) =>
                    table.target.isIn(
                      TrackerSource.values.map((source) => source.name),
                    ) &
                    table.state.isNotIn([
                      'confirmed',
                      'superseded',
                      'unsupported',
                    ]),
              ))
              .get();
      for (final op
          in history
            ..sort((a, b) => a.occurredAtMs.compareTo(b.occurredAtMs))) {
        if (claimed.contains(op.operationId)) continue;
        final deliveries = pending
            .where((delivery) => delivery.operationId == op.operationId)
            .toList();
        final row = byLocal[op.localId];
        if (deliveries.isEmpty || row == null) continue;
        final current = UserMediaState.fromJson(
          _jsonMap(row.canonicalStateJson),
        );
        final recovered = _recoverOperationJournalEntry(
          op,
          deliveries,
          current.identity,
        );
        if (recovered == null) continue;
        final after = _jsonMap(op.afterJson)['state'];
        final intended = after is Map
            ? UserMediaState.fromJson(Map<String, dynamic>.from(after))
            : null;
        final fields = recovered.patch.fields
            .where(
              (field) =>
                  intended == null ||
                  _jsonEquivalent(
                    _canonicalFieldValue(
                      field.name,
                      current,
                      membership: row.inLibrary,
                      favorite: row.favorite,
                    ),
                    _canonicalFieldValue(
                      field.name,
                      intended,
                      membership: true,
                      favorite: row.favorite,
                    ),
                  ),
            )
            .toSet();
        if (recovered.patch.delete && row.inLibrary) {
          fields.clear();
        }
        if ((recovered.patch.delete && row.inLibrary) ||
            (!recovered.patch.delete && fields.isEmpty)) {
          for (final delivery in deliveries) {
            await (database.update(database.outboxDeliveryRecords)..where(
                  (table) => table.deliveryId.equals(delivery.deliveryId),
                ))
                .write(
                  const OutboxDeliveryRecordsCompanion(
                    state: Value('superseded'),
                    lastError: Value(
                      'Newer canonical edits replaced this operation.',
                    ),
                  ),
                );
          }
        } else {
          journal.add(
            SyncJournalEntry.fromJson({
              ...recovered.toJson(),
              'patch': _patchSubset(recovered.patch, fields).toJson(),
              'readbackBeforeWrite': true,
            }),
          );
        }
      }
      await _writeBucketLocked(
        'tracking.journal',
        journal.map((job) => job.toJson()).toList(),
      );
      await markMigrationComplete('sync.independent.v3');
    });
  }

  Future<void> recoverLegacyOperationDeliveries() async {
    await initialize();
    if (await hasMigration('journal.operationReplay.v2')) return;
    await database.transaction(() async {
      final List<SyncJournalEntry> old = await loadJournal();
      if (old.every((SyncJournalEntry entry) => entry.operationId != null)) {
        await markMigrationComplete('journal.operationReplay.v2');
        return;
      }
      final List<OutboxDeliveryRecord> pending =
          await (database.select(database.outboxDeliveryRecords)..where(
                (OutboxDeliveryRecords table) =>
                    table.target.isIn(
                      TrackerSource.values.map((source) => source.name),
                    ) &
                    table.state.isNotValue('confirmed'),
              ))
              .get();
      final Set<String> pendingIds = pending
          .map((OutboxDeliveryRecord row) => row.operationId)
          .toSet();
      final List<LibraryOperationRecord> operations = pendingIds.isEmpty
          ? const <LibraryOperationRecord>[]
          : await (database.select(database.libraryOperationRecords)..where(
                  (LibraryOperationRecords table) =>
                      table.operationId.isIn(pendingIds),
                ))
                .get();
      operations.sort((a, b) {
        final int time = a.occurredAtMs.compareTo(b.occurredAtMs);
        return time != 0 ? time : a.operationId.compareTo(b.operationId);
      });
      final Set<String> claimed = old
          .map((SyncJournalEntry entry) => entry.operationId)
          .whereType<String>()
          .toSet();
      final List<SyncJournalEntry> recovered = <SyncJournalEntry>[];
      for (final SyncJournalEntry legacy in old) {
        if (legacy.operationId != null) {
          recovered.add(legacy);
          continue;
        }
        final String? localId = await _localIdForIdentityLocked(
          legacy.identity,
        );
        final Set<TrackerSource> expected = <TrackerSource>{
          ...legacy.pendingTargets,
          ...legacy.awaitingRemoteTargets,
        };
        final Set<TrackerSource> covered = <TrackerSource>{};
        for (final LibraryOperationRecord operation in operations) {
          if (operation.localId != localId ||
              !claimed.add(operation.operationId)) {
            continue;
          }
          final List<OutboxDeliveryRecord> deliveries = pending
              .where(
                (OutboxDeliveryRecord row) =>
                    row.operationId == operation.operationId &&
                    expected.any(
                      (TrackerSource target) => target.name == row.target,
                    ),
              )
              .toList(growable: false);
          if (deliveries.isEmpty) {
            claimed.remove(operation.operationId);
            continue;
          }
          final SyncJournalEntry? entry = _recoverOperationJournalEntry(
            operation,
            deliveries,
            legacy.identity,
          );
          if (entry == null) {
            claimed.remove(operation.operationId);
            continue;
          }
          recovered.add(entry);
          covered.addAll(<TrackerSource>{
            ...entry.pendingTargets,
            ...entry.awaitingRemoteTargets,
          });
        }
        final Set<TrackerSource> remainingPending = <TrackerSource>{
          ...legacy.pendingTargets,
        }..removeAll(covered);
        final Set<TrackerSource> remainingAwaiting = <TrackerSource>{
          ...legacy.awaitingRemoteTargets,
        }..removeAll(covered);
        if (remainingPending.isNotEmpty || remainingAwaiting.isNotEmpty) {
          recovered.add(
            SyncJournalEntry(
              identity: legacy.identity,
              patch: legacy.patch,
              pendingTargets: remainingPending,
              awaitingRemoteTargets: remainingAwaiting,
              createdAt: legacy.createdAt,
              updatedAt: legacy.updatedAt,
              mediaTitle: legacy.mediaTitle,
              providerEntryIds: legacy.providerEntryIds,
              targetAccountIds: legacy.targetAccountIds,
              readbackBeforeWrite: true,
            ),
          );
        }
      }
      await _writeBucketLocked(
        'tracking.journal',
        recovered.map((SyncJournalEntry entry) => entry.toJson()).toList(),
      );
      await markMigrationComplete('journal.operationReplay.v2');
    });
  }

  SyncJournalEntry? _recoverOperationJournalEntry(
    LibraryOperationRecord operation,
    List<OutboxDeliveryRecord> deliveries,
    MediaIdentity fallbackIdentity,
  ) {
    final Map<String, dynamic> after = _jsonMap(operation.afterJson);
    final Map<String, dynamic> before = _jsonMap(operation.beforeJson);
    final Object? rawState = after['state'];
    final Object? rawPrevious = before['state'];
    final UserMediaState? state = rawState is Map
        ? UserMediaState.fromJson(Map<String, dynamic>.from(rawState))
        : null;
    final UserMediaState? previous = rawPrevious is Map
        ? UserMediaState.fromJson(Map<String, dynamic>.from(rawPrevious))
        : null;
    final bool remove = operation.intent == LibraryMutationIntent.remove.name;
    if (!remove && state == null && after['favorite'] is! bool) return null;
    final Set<String> changed = _jsonStringSet(operation.fieldsJson);
    final Set<UserMediaField> fields = changed
        .map(_fieldFromPersistedName)
        .whereType<UserMediaField>()
        .toSet();
    if (changed.contains('membership') && state != null) {
      fields.addAll(<UserMediaField>{
        UserMediaField.status,
        UserMediaField.progress,
      });
    }
    UserMediaPatch patch = remove
        ? UserMediaPatch(delete: true)
        : state == null
        ? UserMediaPatch()
        : _patchFromState(state, fields);
    if (after['favorite'] is bool) {
      patch = patch.mergedWith(
        UserMediaPatch(favorite: after['favorite'] as bool),
      );
    }
    final Set<TrackerSource> pendingTargets = <TrackerSource>{};
    final Set<TrackerSource> awaitingTargets = <TrackerSource>{};
    final Map<TrackerSource, String> accountIds = <TrackerSource, String>{};
    for (final OutboxDeliveryRecord delivery in deliveries) {
      final TrackerSource target = TrackerSource.fromName(delivery.target);
      if (delivery.state == 'delivered') {
        awaitingTargets.add(target);
      } else {
        pendingTargets.add(target);
      }
      if (delivery.accountId != null) {
        accountIds[target] = delivery.accountId!;
      }
    }
    final DateTime occurredAt = DateTime.fromMillisecondsSinceEpoch(
      operation.occurredAtMs,
      isUtc: true,
    );
    return SyncJournalEntry(
      operationId: operation.operationId,
      identity: (state?.identity ?? previous?.identity ?? fallbackIdentity)
          .merge(fallbackIdentity),
      patch: patch,
      pendingTargets: pendingTargets,
      awaitingRemoteTargets: awaitingTargets,
      createdAt: occurredAt,
      updatedAt: occurredAt,
      mediaTitle: operation.title ?? state?.mediaItem.title,
      targetAccountIds: accountIds,
      readbackBeforeWrite: true,
    );
  }
}
