part of '../canonical_library_repository.dart';

/// Changes on their way to the connected accounts.
extension LibraryDeliveries on CanonicalLibraryRepository {
  /// Google Drive sync was removed. Drops what it left behind: the queue of
  /// changes to upload and the full title copies kept only for that queue.
  /// Runs once, in short steps that let other writes in between.
  Future<void> removeDriveQueue() async {
    const migration = 'drive.removed.v1';
    await initialize();
    if (await hasMigration(migration)) return;
    Future<void> clear(String table, String id, String where) async {
      while (await database.customUpdate(
            'DELETE FROM $table WHERE $id IN '
            '(SELECT $id FROM $table WHERE $where LIMIT 500)',
            updateKind: UpdateKind.delete,
          ) >
          0) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    await clear(
      'outbox_delivery_records',
      'delivery_id',
      "target IN ('drive', 'drive.playback')",
    );
    await clear(
      'library_operation_records',
      'operation_id',
      "origin_kind = 'system' AND visible_in_log = 0 "
          "AND fields_json = '[\"metadata\"]' AND operation_id NOT IN "
          '(SELECT operation_id FROM outbox_delivery_records)',
    );
    await clear(
      'sync_cursor_records',
      'scope',
      "scope LIKE 'drive.%' OR scope LIKE 'playback.%'",
    );
    // A browser may stop halfway through rewriting the file. It keeps the
    // free space and fills it again instead.
    if (!kIsWeb) {
      Future<int> pages(String name) async =>
          (await database.customSelect('PRAGMA $name').getSingle()).read<int>(
            name,
          );
      if (await pages('freelist_count') * 2 > await pages('page_count')) {
        await database.customStatement('VACUUM');
      }
    }
    await markMigrationComplete(migration);
  }

  /// Destination snapshots are observations/acknowledgments only. Even newer
  /// external values cannot edit local fields or create library entries.
  Future<ProviderReconciliationResult> _reconcileOutgoingMirrorLocked({
    required TrackerSource source,
    required String accountId,
    required String mediaKind,
    required Map<String, UserMediaState> incomingByLocal,
    required List<UserMediaState> states,
    required List<SyncJournalEntry> journal,
    required DateTime now,
  }) async {
    final revisionsByLocal = {
      for (final row
          in await database.select(database.canonicalLibraryRecords).get())
        row.localId: _jsonMap(row.fieldRevisionsJson),
    };
    for (final entry in incomingByLocal.entries) {
      await _writeFullProviderSnapshotLocked(
        localId: entry.key,
        source: source,
        accountId: accountId,
        state: entry.value,
        destructiveConfirmationCount: 0,
        fetchedAt: now,
      );
      final current = states
          .where((state) => state.identity.localId == entry.key)
          .firstOrNull;
      if (current == null) {
        final deleted = await (database.select(
          database.canonicalLibraryRecords,
        )..where((table) => table.localId.equals(entry.key))).getSingleOrNull();
        // Remote-only titles are not imported or removed. Only a local
        // tombstone with exact identity evidence authorizes a remote deletion.
        if (deleted != null && !deleted.inLibrary) {
          await _queueMirrorMutationLocked(
            current: UserMediaState.fromJson(
              _jsonMap(deleted.canonicalStateJson),
            ),
            patch: UserMediaPatch(delete: true),
            source: source,
            accountId: accountId,
            journal: journal,
            now: now,
          );
        }
      }
    }
    for (final current in states.where(
      (state) => state.identity.mediaKind == mediaKind,
    )) {
      final incoming = incomingByLocal[current.identity.localId];
      final originalFields = providerEntryFields(
        current.source,
        mediaKind: mediaKind,
      );
      final revisions = revisionsByLocal[current.identity.localId] ?? const {};
      final providerData = current.providerStates[source]?.data ?? const {};
      bool knownLocally(UserMediaField field) {
        final key = switch (field) {
          UserMediaField.malPriority => 'priority',
          UserMediaField.malRewatchValue =>
            mediaKind == 'manga' ? 'rereadValue' : 'rewatchValue',
          UserMediaField.malTags => 'tags',
          _ => field.name,
        };
        return revisions.containsKey(field.name) ||
            (originalFields.contains(field) &&
                providerReturnedField(current, current.source, field)) ||
            providerData.containsKey(key) ||
            (field == UserMediaField.startedAt && current.startedAt != null) ||
            (field == UserMediaField.completedAt &&
                current.completedAt != null);
      }

      final fields = providerEntryFields(source, mediaKind: mediaKind)
          .where(
            (field) =>
                knownLocally(field) &&
                (incoming == null ||
                    (providerReturnedField(incoming, source, field) &&
                        !providerConfirmsPatch(
                          _patchFromState(current, {field}),
                          incoming,
                          source,
                        ))),
          )
          .toSet();
      if (fields.isNotEmpty) {
        await _queueMirrorMutationLocked(
          current: current,
          patch: _patchFromState(current, fields),
          source: source,
          accountId: accountId,
          journal: journal,
          now: now,
        );
      }
    }
    await _writeBucketLocked(
      'tracking.journal',
      journal.map((job) => job.toJson()).toList(),
    );
    await database
        .into(database.syncCursorRecords)
        .insertOnConflictUpdate(
          SyncCursorRecordsCompanion.insert(
            scope: 'provider-account:${source.name}:$accountId',
            cursor: 'approved',
            metadataJson: Value(jsonEncode({'outgoingOnly': true})),
            updatedAtMs: now.millisecondsSinceEpoch,
          ),
        );
    return ProviderReconciliationResult(states: states, journal: journal);
  }

  Future<void> _queueMirrorMutationLocked({
    required UserMediaState current,
    required UserMediaPatch patch,
    required TrackerSource source,
    required String accountId,
    required List<SyncJournalEntry> journal,
    required DateTime now,
  }) async {
    final pending = journal
        .where(
          (job) =>
              job.identity.matches(current.identity) &&
              job.tracks(source) &&
              (job.targetAccountIds[source] == null ||
                  job.targetAccountIds[source] == accountId),
        )
        .toList();
    if (patch.delete && pending.any((job) => job.patch.delete)) return;
    if (patch.delete) {
      // A verified local tombstone wins over older queued additions/updates.
      // Retire only this account's transport lane, preserving every operation.
      for (final job in pending) {
        final index = journal.indexOf(job);
        journal[index] = job.confirmedBy(source);
        if (job.operationId != null) {
          await (database.update(database.outboxDeliveryRecords)..where(
                (table) =>
                    table.operationId.equals(job.operationId!) &
                    table.target.equals(source.name) &
                    (table.accountId.equals(accountId) |
                        table.accountId.isNull()) &
                    table.state.isNotIn([
                      'confirmed',
                      'superseded',
                      'unsupported',
                    ]),
              ))
              .write(
                const OutboxDeliveryRecordsCompanion(
                  state: Value('superseded'),
                  lastError: Value('Replaced by the current local deletion.'),
                ),
              );
        }
      }
      journal.removeWhere((job) => job.isSettled);
    }
    if (!patch.delete) {
      final queuedFields = pending.expand((job) => job.patch.fields).toSet();
      patch = _patchSubset(patch, patch.fields.difference(queuedFields));
      if (patch.fields.isEmpty) return;
    }
    final operationId = const Uuid().v7();
    final row =
        await (database.select(
              database.canonicalLibraryRecords,
            )..where((table) => table.localId.equals(current.identity.localId)))
            .getSingle();
    // This is transport work, not a new edit: preserve all canonical values,
    // revision clocks. The durable payload survives restart.
    await database
        .into(database.libraryOperationRecords)
        .insert(
          LibraryOperationRecordsCompanion.insert(
            operationId: operationId,
            localId: current.identity.localId,
            deviceId: await deviceId(),
            originKind: LibraryOriginKind.system.name,
            originId: Value('mirror:${source.name}:$accountId'),
            intent: patch.delete
                ? LibraryMutationIntent.remove.name
                : LibraryMutationIntent.edit.name,
            fieldsJson: jsonEncode(
              patch.delete
                  ? ['membership']
                  : patch.fields.map((field) => field.name).toList(),
            ),
            beforeJson: jsonEncode({'state': current.toJson()}),
            afterJson: jsonEncode(
              patch.delete ? <String, dynamic>{} : {'state': current.toJson()},
            ),
            baseRevisionsJson: row.fieldRevisionsJson,
            resultingRevisionsJson: row.fieldRevisionsJson,
            targetsJson: jsonEncode([source.name]),
            title: Value(current.mediaItem.title),
            visibleInLog: const Value(false),
            occurredAtMs: now.millisecondsSinceEpoch,
          ),
        );
    await database
        .into(database.outboxDeliveryRecords)
        .insert(
          OutboxDeliveryRecordsCompanion.insert(
            deliveryId: '$operationId:${source.name}:$accountId:mirror',
            operationId: operationId,
            target: source.name,
            accountId: Value(accountId),
            state: 'pending',
          ),
        );
    journal.add(
      SyncJournalEntry(
        operationId: operationId,
        identity: current.identity,
        patch: patch,
        pendingTargets: {source},
        targetAccountIds: {source: accountId},
        createdAt: now,
        updatedAt: now,
        mediaTitle: current.mediaItem.title,
      ),
    );
  }

  Future<Set<UserMediaField>> unobservedDeliveryFields(
    SyncJournalEntry mutation,
    TrackerSource source,
    String accountId,
  ) async {
    await initialize();
    if (mutation.patch.delete) return const {};
    final localId = await _localIdForIdentityLocked(mutation.identity);
    if (localId == null) return const {};
    final row =
        await (database.select(database.providerSnapshotRecords)..where(
              (table) =>
                  table.localId.equals(localId) &
                  table.provider.equals(source.name) &
                  table.accountId.equals(accountId),
            ))
            .getSingleOrNull();
    final snapshot = row == null ? null : _providerStateFromSnapshot(row);
    // A title absent from a complete reconciled list is a legitimate new add.
    if (snapshot == null) return const {};
    return mutation.patch.fields
        .intersection(
          providerEntryFields(source, mediaKind: mutation.identity.mediaKind),
        )
        .where((field) => !providerReturnedField(snapshot, source, field))
        .toSet();
  }

  Future<List<SyncJournalEntry>> loadJournal() =>
      _loadBucket('tracking.journal', SyncJournalEntry.fromJson);

  // Re-send the winning operation, without stamping a repair as a new edit.
  Future<void> _queueCanonicalRepairLocked(
    UserMediaState current,
    UserMediaField field,
    Object? revision,
    TrackerSource source,
    String accountId,
    List<SyncJournalEntry> journal, {
    bool onlyIfUnsent = false,
  }) async {
    if (journal.any(
      (job) =>
          job.identity.matches(current.identity) &&
          job.tracks(source) &&
          (job.targetAccountIds[source] == null ||
              job.targetAccountIds[source] == accountId) &&
          job.patch.touches(field),
    )) {
      return;
    }
    final leaves = _revisionLeaves(revision).map(_jsonMap).toList()
      ..sort((a, b) => _revisionEditTime(b).compareTo(_revisionEditTime(a)));
    if (leaves.isEmpty) return;
    final operationId = leaves.first['operationId']?.toString();
    final operation = operationId == null
        ? null
        : await (database.select(database.libraryOperationRecords)
                ..where((table) => table.operationId.equals(operationId)))
              .getSingleOrNull();
    if (operation == null) return;
    if (onlyIfUnsent) {
      final confirmed =
          await (database.select(database.outboxDeliveryRecords)
                ..where(
                  (table) =>
                      table.operationId.equals(operation.operationId) &
                      table.target.equals(source.name) &
                      table.accountId.equals(accountId) &
                      table.state.equals('confirmed'),
                )
                ..limit(1))
              .getSingleOrNull();
      if (confirmed != null) return;
    }
    final at = DateTime.fromMillisecondsSinceEpoch(
      _revisionEditTime(revision),
      isUtc: true,
    );
    final existing = journal.indexWhere(
      (job) =>
          job.operationId == operationId &&
          (job.targetAccountIds[source] == null ||
              job.targetAccountIds[source] == accountId),
    );
    final patch = _patchFromState(current, {field});
    if (existing < 0) {
      journal.add(
        SyncJournalEntry(
          operationId: operationId,
          identity: current.identity,
          patch: patch,
          pendingTargets: {source},
          createdAt: at,
          updatedAt: at,
          mediaTitle: current.mediaItem.title,
          targetAccountIds: {source: accountId},
        ),
      );
    } else {
      final job = journal[existing];
      journal[existing] = SyncJournalEntry.fromJson({
        ...job.toJson(),
        'patch': job.patch.mergedWith(patch).toJson(),
        'pendingTargets': {
          ...job.pendingTargets,
          source,
        }.map((target) => target.name).toList(),
        'targetAccountIds': {
          ...job.targetAccountIds.map(
            (key, value) => MapEntry(key.name, value),
          ),
          source.name: accountId,
        },
      });
    }
    final deliveries =
        await (database.select(database.outboxDeliveryRecords)..where(
              (table) =>
                  table.operationId.equals(operation.operationId) &
                  table.target.equals(source.name) &
                  (table.accountId.equals(accountId) |
                      table.accountId.isNull()),
            ))
            .get();
    final existingDelivery =
        deliveries.where((row) => row.accountId == accountId).firstOrNull ??
        deliveries.firstOrNull;
    if (existingDelivery != null) {
      // The primary delivery ID may differ from a repair ID, but both identify
      // the same operation/provider/account. Reuse it instead of violating the
      // natural unique key; the immutable operation keeps the audit history.
      await (database.update(database.outboxDeliveryRecords)..where(
            (table) => table.deliveryId.equals(existingDelivery.deliveryId),
          ))
          .write(
            OutboxDeliveryRecordsCompanion(
              accountId: Value(accountId),
              state: const Value('pending'),
              nextAttemptAtMs: Value(
                DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
              deliveredAtMs: const Value(null),
              confirmedAtMs: const Value(null),
              lastError: const Value(
                'Catalog has an older edit; queued the current canonical value.',
              ),
            ),
          );
      return;
    }
    await database
        .into(database.outboxDeliveryRecords)
        .insertOnConflictUpdate(
          OutboxDeliveryRecordsCompanion.insert(
            deliveryId: '$operationId:${source.name}:$accountId:reconcile',
            operationId: operation.operationId,
            target: source.name,
            accountId: Value(accountId),
            state: 'pending',
            nextAttemptAtMs: Value(
              DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
            lastError: const Value(
              'Catalog has an older edit; queued the current canonical value.',
            ),
          ),
        );
  }

  Future<void> saveJournal(List<SyncJournalEntry> values) => _writeBucket(
    'tracking.journal',
    values.map((SyncJournalEntry value) => value.toJson()).toList(),
  );

  Future<void> saveJournalChanges(
    List<SyncJournalEntry> before,
    List<SyncJournalEntry> after,
  ) async {
    await initialize();
    await database.transaction(() async {
      String key(SyncJournalEntry entry) =>
          entry.operationId ??
          'legacy:${jsonEncode(entry.identity.toJson())}:${entry.createdAt.toIso8601String()}:${jsonEncode(entry.patch.toJson())}';
      final Map<String, SyncJournalEntry> live = {
        for (final entry in await loadJournal()) key(entry): entry,
      };
      final Map<String, SyncJournalEntry> next = {
        for (final entry in after) key(entry): entry,
      };
      for (final entry in before) {
        final current = live[key(entry)];
        final changed = next.remove(key(entry));
        if (current == null) continue;
        // Independent workers may settle different targets of the same job.
        // Apply only transport deltas; never overwrite a concurrently rebased patch.
        final removedPending = entry.pendingTargets.difference(
          changed?.pendingTargets ?? {},
        );
        final removedAwaiting = entry.awaitingRemoteTargets.difference(
          changed?.awaitingRemoteTargets ?? {},
        );
        final addedAwaiting =
            (changed?.awaitingRemoteTargets ?? <TrackerSource>{})
                .difference(entry.awaitingRemoteTargets)
                .intersection(current.pendingTargets);
        final merged = SyncJournalEntry(
          operationId: current.operationId,
          identity: current.identity,
          patch: current.patch,
          createdAt: current.createdAt,
          updatedAt: current.updatedAt,
          mediaTitle: current.mediaTitle,
          providerEntryIds: current.providerEntryIds,
          targetAccountIds: current.targetAccountIds,
          readbackBeforeWrite:
              current.readbackBeforeWrite ||
              (changed?.readbackBeforeWrite ?? false),
          pendingTargets: current.pendingTargets.difference(removedPending),
          awaitingRemoteTargets: {
            ...current.awaitingRemoteTargets,
            ...addedAwaiting,
          }..removeAll(removedAwaiting),
        );
        if (merged.isSettled) {
          live.remove(key(entry));
        } else {
          live[key(entry)] = merged;
        }
      }
      final Set<String> baselineIds = before.map(key).toSet();
      for (final entry in next.values) {
        if (!baselineIds.contains(key(entry))) {
          live.putIfAbsent(key(entry), () => entry);
        }
      }
      await _writeBucketLocked(
        'tracking.journal',
        live.values.map((e) => e.toJson()).toList(),
      );
    });
  }

  Future<void> updateTrackerDelivery({
    String? operationId,
    String? accountId,
    required MediaIdentity identity,
    required TrackerSource target,
    required String state,
    String? error,
    DateTime? nextAttemptAt,
  }) async {
    await initialize();
    await database.transaction(() async {
      final String? localId = await _localIdForIdentityLocked(identity);
      if (localId == null) return;
      final List<LibraryOperationRecord> operations =
          await (database.select(database.libraryOperationRecords)..where(
                (LibraryOperationRecords table) =>
                    table.localId.equals(localId) &
                    (operationId == null
                        ? const Constant(true)
                        : table.operationId.equals(operationId)),
              ))
              .get();
      final Set<String> operationIds = operations
          .map((LibraryOperationRecord value) => value.operationId)
          .toSet();
      if (operationIds.isEmpty) return;
      final List<OutboxDeliveryRecord> deliveries =
          await (database.select(database.outboxDeliveryRecords)..where(
                (OutboxDeliveryRecords table) =>
                    table.target.equals(target.name) &
                    table.operationId.isIn(operationIds) &
                    table.state.isIn(const [
                      'pending',
                      'retry',
                      'sending',
                      'delivered',
                      'blocked',
                    ]),
              ))
              .get();
      // A pre-v2 journal entry might represent several historic operations.
      // Never bulk-confirm them from one provider read-back.
      if (operationId == null && deliveries.length != 1) return;
      final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final updatedIds = <String>{};
      for (final OutboxDeliveryRecord original in deliveries) {
        if (accountId != null &&
            original.accountId != null &&
            original.accountId != accountId) {
          continue;
        }
        final delivery = await _accountDeliveryLocked(original, accountId);
        if (delivery == null || !updatedIds.add(delivery.deliveryId)) continue;
        await (database.update(database.outboxDeliveryRecords)..where(
              (OutboxDeliveryRecords table) =>
                  table.deliveryId.equals(delivery.deliveryId),
            ))
            .write(
              OutboxDeliveryRecordsCompanion(
                accountId: Value<String?>(accountId ?? delivery.accountId),
                state: Value<String>(state),
                lastAttemptAtMs: state == 'sending'
                    ? Value(now)
                    : const Value.absent(),
                nextAttemptAtMs: Value(
                  nextAttemptAt?.toUtc().millisecondsSinceEpoch,
                ),
                attempts: Value<int>(
                  delivery.attempts + (state == 'sending' ? 1 : 0),
                ),
                deliveredAtMs: state == 'delivered' || state == 'confirmed'
                    ? Value<int>(delivery.deliveredAtMs ?? now)
                    : const Value<int?>.absent(),
                confirmedAtMs: state == 'confirmed'
                    ? Value<int>(now)
                    : const Value<int?>.absent(),
                lastError: Value<String?>(error),
              ),
            );
        if (state == 'confirmed') {
          final operation = operations.firstWhere(
            (op) => op.operationId == delivery.operationId,
          );
          final providerAccount = accountId ?? delivery.accountId;
          if (providerAccount != null) {
            await _advanceConfirmedProviderSnapshotLocked(
              operation,
              target,
              providerAccount,
            );
          }
        }
      }
    });
  }

  Future<OutboxDeliveryRecord?> _accountDeliveryLocked(
    OutboxDeliveryRecord delivery,
    String? accountId,
  ) async {
    if (accountId == null || delivery.accountId != null) return delivery;
    final bound =
        await (database.select(database.outboxDeliveryRecords)..where(
              (table) =>
                  table.operationId.equals(delivery.operationId) &
                  table.target.equals(delivery.target) &
                  table.accountId.equals(accountId),
            ))
            .getSingleOrNull();
    if (bound == null) return delivery;
    // Older queues can leave an unbound alias alongside a bound
    // row. Retain the alias for the history, but never bind both to
    // the same unique operation/provider/account or resurrect settled work.
    await (database.update(
      database.outboxDeliveryRecords,
    )..where((table) => table.deliveryId.equals(delivery.deliveryId))).write(
      const OutboxDeliveryRecordsCompanion(
        state: Value('superseded'),
        nextAttemptAtMs: Value(null),
        lastError: Value('Replaced by the existing account-scoped delivery.'),
      ),
    );
    return const [
          'confirmed',
          'superseded',
          'unsupported',
          'cancelled',
        ].contains(bound.state)
        ? null
        : bound;
  }
}

List<SyncJournalEntry> _mergeJournalMutation(
  List<SyncJournalEntry> journal,
  SyncJournalEntry incoming,
) {
  final List<SyncJournalEntry> result = <SyncJournalEntry>[...journal];
  if (incoming.operationId != null) {
    result.add(incoming);
    return result;
  }
  final int index = result.indexWhere(
    (SyncJournalEntry current) => current.identity.matches(incoming.identity),
  );
  if (index < 0) {
    result.add(incoming);
  } else {
    result[index] = result[index].mergedWith(incoming);
  }
  return result;
}
