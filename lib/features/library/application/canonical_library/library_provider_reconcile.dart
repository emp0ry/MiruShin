part of '../canonical_library_repository.dart';

/// Takes in the list of a connected account.
extension LibraryProviderReconcile on CanonicalLibraryRepository {
  Future<ProviderReconciliationResult> reconcileProviderSnapshot({
    required TrackerSource source,
    required String accountId,
    required String mediaKind,
    required List<UserMediaState> remote,
    required List<SyncJournalEntry> journal,
    required Set<TrackerSource> propagationTargets,
    required bool completeSnapshot,
    TrackerSource? authoritativeSource,
    bool catalogAuthoritative = false,
    Map<TrackerSource, String> propagationAccountIds =
        const <TrackerSource, String>{},
  }) async {
    await initialize();
    return database.transaction(() async {
      final bool followCatalog =
          catalogAuthoritative && source == authoritativeSource;
      final DateTime now = DateTime.now().toUtc();
      final int nowMs = now.millisecondsSinceEpoch;
      final List<UserMediaState> states = await loadTrackingStates();
      final List<SyncJournalEntry> liveJournal = await loadJournal();
      final String accountScope = 'provider-account:${source.name}:$accountId';
      final SyncCursorRecord? accountCursor =
          await (database.select(database.syncCursorRecords)..where(
                (SyncCursorRecords table) => table.scope.equals(accountScope),
              ))
              .getSingleOrNull();
      // Only an approved inbound account can apply the active-list preview.
      // Account approval and absence checks require the full snapshot.
      if (!completeSnapshot &&
          (source != authoritativeSource ||
              accountCursor?.cursor != 'approved' ||
              remote.isEmpty)) {
        return ProviderReconciliationResult(
          states: states,
          journal: liveJournal,
          requiresAccountApproval: accountCursor?.cursor != 'approved',
        );
      }
      final Map<String, dynamic> accountMetadata = _jsonMap(
        accountCursor?.metadataJson,
      );
      final Set<String> localIdsForKind =
          (await (database.select(database.canonicalMediaRecords)..where(
                    (CanonicalMediaRecords table) =>
                        table.mediaKind.equals(mediaKind),
                  ))
                  .get())
              .map((CanonicalMediaRecord row) => row.localId)
              .toSet();
      final List<ProviderSnapshotRecord> previousRows =
          await (database.select(database.providerSnapshotRecords)..where(
                (ProviderSnapshotRecords table) =>
                    table.provider.equals(source.name) &
                    table.accountId.equals(accountId) &
                    table.localId.isIn(localIdsForKind),
              ))
              .get();
      final Map<String, ProviderSnapshotRecord> previousByLocal =
          <String, ProviderSnapshotRecord>{
            for (final ProviderSnapshotRecord row in previousRows)
              row.localId: row,
          };

      final Map<String, UserMediaState> incomingByLocal =
          <String, UserMediaState>{};
      for (final UserMediaState incoming in remote) {
        if (incoming.identity.mediaKind != mediaKind) continue;
        await _repairExactProviderShellLocked(
          identity: incoming.identity,
          source: source,
        );
        final String localId = await _resolveOrCreateMediaLocked(
          identity: incoming.identity,
          mediaItem: incoming.mediaItem,
        );
        bool ambiguous = false;
        for (final provider in TrackerSource.values) {
          final id = incoming.identity.idFor(provider);
          if (id == null) continue;
          final binding =
              await (database.select(database.providerBindingRecords)..where(
                    (table) =>
                        table.provider.equals(provider.name) &
                        table.mediaKind.equals(mediaKind) &
                        table.externalMediaId.equals(id),
                  ))
                  .getSingleOrNull();
          if (binding != null && binding.localId != localId) ambiguous = true;
        }
        if (ambiguous) continue;
        // Schedule/catalog changes are independent of user-list edit dates.
        // Persist them even when reconciliation accepts no tracking fields,
        // including when this provider is an outgoing-only mirror.
        await _refreshLibraryPresentationLocked(localId);
        final MediaIdentity identity = MediaIdentity(
          localId: localId,
          kind: incoming.identity.mediaKind,
          anilistId: incoming.identity.anilistId,
          malId: incoming.identity.malId,
          shikimoriId: incoming.identity.shikimoriId,
        );
        final UserMediaState normalized = incoming.withIdentity(identity);
        incomingByLocal[localId] = normalized;
        final ProviderUserMediaState? providerState =
            normalized.providerStates[source];
        final int? externalId = identity.idFor(source);
        if (externalId != null) {
          await _upsertBindingLocked(
            localId: localId,
            provider: source.name,
            mediaKind: identity.mediaKind,
            externalMediaId: externalId,
            providerEntryId: providerState?.entryId,
            evidence: 'authenticated_provider_snapshot',
          );
        }
      }

      // Exact-identity repair may have merged rows and re-pointed journal aliases.
      // Never save the pre-repair list back over those verified changes.
      states
        ..clear()
        ..addAll(await loadTrackingStates());
      liveJournal
        ..clear()
        ..addAll(await loadJournal());
      if (authoritativeSource != null && source != authoritativeSource) {
        return _reconcileOutgoingMirrorLocked(
          source: source,
          accountId: accountId,
          mediaKind: mediaKind,
          incomingByLocal: incomingByLocal,
          states: states,
          journal: liveJournal,
          now: now,
        );
      }
      final awaitingApproval =
          accountCursor == null || accountCursor.cursor == 'pending';
      final autoApprove =
          completeSnapshot &&
          awaitingApproval &&
          source == authoritativeSource &&
          propagationTargets.isEmpty &&
          states.isEmpty &&
          // Guest hearts have no tracker destination, even when toggled off.
          liveJournal.every(
            (job) =>
                job.isSettled &&
                !job.patch.delete &&
                job.patch.touches(UserMediaField.favorite) &&
                !job.patch.touchesLibraryState,
          ) &&
          await _canImportIntoEmptyWorkspace(accountScope);
      if (autoApprove) {
        // An empty workspace can read its selected catalog without making
        // a merge decision or sending tracker updates on the first import.
        accountMetadata['automaticInitialImport'] = true;
      } else if (accountCursor?.cursor != 'approved') {
        if (awaitingApproval) {
          for (final MapEntry<String, UserMediaState> incoming
              in incomingByLocal.entries) {
            await _writeFullProviderSnapshotLocked(
              localId: incoming.key,
              source: source,
              accountId: accountId,
              state: incoming.value,
              destructiveConfirmationCount: 0,
              fetchedAt: now,
            );
          }
          final Expression<int> previewCount = database
              .providerSnapshotRecords
              .snapshotId
              .count();
          final int previewEntryCount =
              await (database.selectOnly(database.providerSnapshotRecords)
                    ..addColumns(<Expression<Object>>[previewCount])
                    ..where(
                      database.providerSnapshotRecords.provider.equals(
                            source.name,
                          ) &
                          database.providerSnapshotRecords.accountId.equals(
                            accountId,
                          ),
                    ))
                  .map((TypedResult row) => row.read(previewCount) ?? 0)
                  .getSingle();
          accountMetadata['entryCount'] = previewEntryCount;
          accountMetadata['localEntryCount'] = states.length;
          accountMetadata['createdAt'] ??= now.toIso8601String();
          await database
              .into(database.syncCursorRecords)
              .insertOnConflictUpdate(
                SyncCursorRecordsCompanion.insert(
                  scope: accountScope,
                  cursor: 'pending',
                  metadataJson: Value<String>(jsonEncode(accountMetadata)),
                  updatedAtMs: nowMs,
                ),
              );
        }
        return ProviderReconciliationResult(
          states: states,
          journal: liveJournal,
          requiresAccountApproval: true,
        );
      }

      final importedKinds = _dynamicStringSet(
        accountMetadata['importedMediaKinds'],
      );
      final readOnlyInitialImport =
          accountMetadata['automaticInitialImport'] == true &&
          !importedKinds.contains(mediaKind);
      final statesById = {
        for (final state in states) state.identity.localId: state,
      };
      final bool forceInitialImport =
          accountMetadata['initialImport'] == true ||
          !importedKinds.contains(mediaKind);
      final List<_ReconciliationProposal> safeProposals =
          <_ReconciliationProposal>[];
      int pendingDeletions = 0;
      int pendingChanges = 0;
      final observedEditTimes = <String, Map<String, int>>{};
      final staleObservations = <String>{};
      final mirrorOperationIds = authoritativeSource == null
          ? <String>{}
          : (await (database.select(
                  database.libraryOperationRecords,
                )..where((table) => table.originId.like('mirror:%'))).get())
                .map((op) => op.operationId)
                .toSet();
      final foreignOperationIds = authoritativeSource == null
          ? <String>{}
          : (await (database.select(
                  database.libraryOperationRecords,
                )..where((table) => table.originKind.equals('provider'))).get())
                .where((op) => op.originId?.split(':').first != source.name)
                .map((op) => op.operationId)
                .toSet();

      for (final MapEntry<String, UserMediaState> incomingEntry
          in incomingByLocal.entries) {
        final String localId = incomingEntry.key;
        final UserMediaState incoming = incomingEntry.value;
        final ProviderSnapshotRecord? previousRow = previousByLocal[localId];
        final UserMediaState? previousProvider = previousRow == null
            ? null
            : _providerStateFromSnapshot(previousRow);
        final incomingDate = incoming.providerStates[source]?.updatedAt;
        final previousDate =
            previousProvider?.providerStates[source]?.updatedAt;
        if (followCatalog &&
            source == TrackerSource.anilist &&
            incomingDate != null &&
            incomingDate.millisecondsSinceEpoch > 0 &&
            previousDate != null &&
            incomingDate.isBefore(previousDate)) {
          staleObservations.add(localId);
          continue;
        }
        final UserMediaState? current = statesById[localId];
        UserMediaPatch changed = _providerPatchBetween(
          forceInitialImport || (followCatalog && current == null)
              ? null
              : previousProvider,
          incoming,
          source,
        );
        if (current == null) {
          // A pending local deletion wins an unknown/equal source edit date.
          final pendingDelete = liveJournal
              .where(
                (job) =>
                    job.identity.matches(incoming.identity) &&
                    job.tracks(source) &&
                    (job.targetAccountIds[source] == null ||
                        job.targetAccountIds[source] == accountId) &&
                    job.patch.delete,
              )
              .lastOrNull;
          final remoteAt =
              (incoming.providerStates[source]?.updatedAt ?? incoming.updatedAt)
                  .millisecondsSinceEpoch;
          if (followCatalog &&
              pendingDelete != null &&
              (remoteAt <= 0 ||
                  remoteAt <= pendingDelete.updatedAt.millisecondsSinceEpoch)) {
            continue;
          }
          final deleted = await (database.select(
            database.canonicalLibraryRecords,
          )..where((table) => table.localId.equals(localId))).getSingleOrNull();
          if (!followCatalog &&
              deleted != null &&
              !deleted.inLibrary &&
              !_isHiddenPreference(deleted)) {
            final remoteMs =
                (incoming.providerStates[source]?.updatedAt ??
                        incoming.updatedAt)
                    .toUtc()
                    .millisecondsSinceEpoch;
            final deletedMs = _revisionEditTime(
              _jsonMap(deleted.fieldRevisionsJson)['membership'],
            );
            if (remoteMs <= 0 || deletedMs <= 0 || remoteMs == deletedMs) {
              await _recordProviderReviewLocked(
                localId: localId,
                field: 'membership',
                source: source,
                accountId: accountId,
                current: null,
                incoming: incoming,
                reason:
                    'Catalog membership conflicts with a local deletion without a newer edit date.',
              );
              continue;
            }
            if (remoteMs < deletedMs) continue;
          }
        }
        final reviews =
            await (database.select(database.libraryConflictRecords)..where(
                  (table) =>
                      table.localId.equals(localId) &
                      table.state.equals('open'),
                ))
                .get();
        final reviewedFields = reviews
            .where(
              (row) =>
                  _jsonMap(row.incomingValueJson)['provider'] == source.name &&
                  _jsonMap(row.incomingValueJson)['accountId'] == accountId,
            )
            .map((row) => _fieldFromPersistedName(row.fieldName))
            .whereType<UserMediaField>()
            .toSet();
        if (current != null &&
            ((previousRow?.destructiveConfirmationCount ?? 0) > 0 ||
                reviewedFields.isNotEmpty)) {
          final differences = _providerPatchBetween(current, incoming, source);
          changed = changed.mergedWith(
            _patchSubset(
              differences,
              (previousRow?.destructiveConfirmationCount ?? 0) > 0
                  ? differences.fields
                  : reviewedFields,
            ),
          );
        }

        if (current != null &&
            changed.touches(UserMediaField.score) &&
            source != TrackerSource.anilist) {
          final row = await (database.select(
            database.canonicalLibraryRecords,
          )..where((table) => table.localId.equals(localId))).getSingleOrNull();
          final revision = _jsonMap(_jsonMap(row?.fieldRevisionsJson)['score']);
          final operationId = revision['operationId']?.toString();
          if (operationId != null) {
            final delivered =
                await (database.select(database.outboxDeliveryRecords)..where(
                      (table) =>
                          table.operationId.equals(operationId) &
                          table.target.equals(source.name) &
                          table.accountId.equals(accountId) &
                          table.state.equals('confirmed'),
                    ))
                    .getSingleOrNull();
            // Integer-score trackers acknowledge a projection of the precise
            // local score. That echo is not a user edit to the raw score.
            if (delivered != null &&
                (current.score ?? 0).round() == (incoming.score ?? 0)) {
              changed = _patchSubset(
                changed,
                {...changed.fields}..remove(UserMediaField.score),
              );
            }
          }
        }

        if (current != null) {
          final row = await (database.select(
            database.canonicalLibraryRecords,
          )..where((table) => table.localId.equals(localId))).getSingleOrNull();
          final revisions = _jsonMap(row?.fieldRevisionsJson);
          bool importedFromOtherCatalog(UserMediaField field) {
            final leaves = _revisionLeaves(
              revisions[field.name],
            ).map(_jsonMap).toList();
            return leaves.isNotEmpty &&
                leaves.every(
                  (leaf) =>
                      leaf['origin'] == 'provider' &&
                      foreignOperationIds.contains(leaf['operationId']),
                );
          }

          if (authoritativeSource != null) {
            // Revisit data previously imported from an outgoing catalog even
            // if our chosen source's snapshot itself has not changed. Its older
            // entry date cannot let a non-source catalog remain canonical.
            changed = changed.mergedWith(
              _patchSubset(
                _providerPatchBetween(current, incoming, source),
                UserMediaField.values.where(importedFromOtherCatalog).toSet(),
              ),
            );
          }
          if (followCatalog) {
            changed = changed.mergedWith(
              _providerPatchBetween(current, incoming, source),
            );
          }
          final acceptedFields = <UserMediaField>{};
          final acceptedEditTimes = <UserMediaField, int>{};
          bool needsReview = false;
          for (final field in changed.fields) {
            var remoteMs = _providerFieldEditTime(
              incoming,
              previousProvider,
              source,
              field,
            );
            final review = reviews.where((row) {
              final scope = _jsonMap(row.incomingValueJson);
              return row.fieldName == field.name &&
                  scope['provider'] == source.name &&
                  scope['accountId'] == accountId;
            }).firstOrNull;
            if (review != null &&
                previousProvider != null &&
                providerConfirmsPatch(
                  _patchFromState(previousProvider, {field}),
                  incoming,
                  source,
                )) {
              final proposal = _stateFromConflictJson(review.incomingValueJson);
              final proposalMs =
                  DateTime.tryParse(
                    _jsonMap(review.incomingValueJson)['editAt']?.toString() ??
                        '',
                  )?.millisecondsSinceEpoch ??
                  0;
              if (proposal != null &&
                  proposalMs > 0 &&
                  remoteMs > proposalMs &&
                  providerConfirmsPatch(
                    _patchFromState(proposal, {field}),
                    incoming,
                    source,
                  )) {
                // Older snapshots have only an entry-wide timestamp. The
                // pending proposal retains the field date from before an echo.
                remoteMs = proposalMs;
              }
            }
            observedEditTimes.putIfAbsent(localId, () => {})[field.name] =
                remoteMs;
            if (providerConfirmsPatch(
              _patchFromState(current, {field}),
              incoming,
              source,
            )) {
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
              continue;
            }
            if (followCatalog) {
              final pending = liveJournal
                  .where(
                    (job) =>
                        job.identity.matches(incoming.identity) &&
                        job.tracks(source) &&
                        (job.targetAccountIds[source] == null ||
                            job.targetAccountIds[source] == accountId) &&
                        (job.patch.delete || job.patch.touches(field)),
                  )
                  .toList();
              final localEditMs = pending.fold<int>(
                0,
                (latest, job) => job.updatedAt.millisecondsSinceEpoch > latest
                    ? job.updatedAt.millisecondsSinceEpoch
                    : latest,
              );
              if (source == TrackerSource.anilist &&
                  field == UserMediaField.progress) {
                final revision = revisions[field.name];
                final locallyEdited = _revisionOrigins(
                  revision,
                ).any((origin) => origin == 'user' || origin == 'undo');
                final hasAccountHistory =
                    replicaNamespace == 'anilist-$accountId' ||
                    (!forceInitialImport && previousProvider != null);
                final revisionTime = locallyEdited && hasAccountHistory
                    ? _revisionEditTime(revision)
                    : 0;
                final localMs = localEditMs > revisionTime
                    ? localEditMs
                    : revisionTime;
                if (localMs > 0) {
                  final sameAsLastRead =
                      previousProvider != null &&
                      providerReturnedField(previousProvider, source, field) &&
                      providerConfirmsPatch(
                        _patchFromState(previousProvider, {field}),
                        incoming,
                        source,
                      );
                  if (localEditMs == 0 &&
                      revisionTime > 0 &&
                      incomingDate != null &&
                      incomingDate.millisecondsSinceEpoch > localMs) {
                    // AniList can return to the same value we saw before our
                    // edit. A later dated response that differs from the
                    // acknowledged write is a new observation of progress.
                    final operationIds = _revisionLeaves(revision)
                        .map((leaf) => _jsonMap(leaf)['operationId'])
                        .whereType<String>()
                        .toSet();
                    final deliveries =
                        await (database.select(database.outboxDeliveryRecords)
                              ..where(
                                (table) =>
                                    table.operationId.isIn(operationIds) &
                                    table.target.equals(source.name) &
                                    table.accountId.equals(accountId) &
                                    table.state.equals('confirmed') &
                                    table.confirmedAtMs.isNotNull(),
                              )
                              ..orderBy([
                                (table) =>
                                    OrderingTerm.desc(table.confirmedAtMs),
                              ])
                              ..limit(1))
                            .getSingleOrNull();
                    final confirmedAt = deliveries?.confirmedAtMs;
                    if (confirmedAt != null) {
                      if (incomingDate.millisecondsSinceEpoch ~/ 1000 <=
                          confirmedAt ~/ 1000) {
                        // This snapshot predates confirmation of our write.
                        continue;
                      }
                      if (sameAsLastRead && remoteMs <= localMs) {
                        remoteMs = incomingDate.millisecondsSinceEpoch;
                        observedEditTimes[localId]![field.name] = remoteMs;
                      }
                    }
                  }
                  if (remoteMs > 0 && remoteMs ~/ 1000 > localMs ~/ 1000) {
                    acceptedFields.add(field);
                    acceptedEditTimes[field] = remoteMs;
                  } else if ((sameAsLastRead && review == null) ||
                      (remoteMs > 0 && remoteMs ~/ 1000 < localMs ~/ 1000)) {
                    if (revisionTime > 0) {
                      await _queueCanonicalRepairLocked(
                        current,
                        field,
                        revision,
                        source,
                        accountId,
                        liveJournal,
                        onlyIfUnsent: true,
                      );
                    }
                  } else {
                    needsReview = true;
                    await _recordProviderReviewLocked(
                      localId: localId,
                      field: field.name,
                      source: source,
                      accountId: accountId,
                      current: current,
                      incoming: incoming,
                      incomingEditAt: DateTime.fromMillisecondsSinceEpoch(
                        remoteMs,
                        isUtc: true,
                      ),
                      reason:
                          'Could not determine which progress change was later.',
                    );
                    continue;
                  }
                  await _resolveProviderReviewsLocked(
                    localId,
                    field.name,
                    source,
                    accountId,
                  );
                  continue;
                }
              }
              if (pending.isEmpty || (remoteMs > 0 && remoteMs > localEditMs)) {
                acceptedFields.add(field);
                acceptedEditTimes[field] = remoteMs;
              }
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
              continue;
            }
            if (authoritativeSource != null &&
                importedFromOtherCatalog(field)) {
              acceptedFields.add(field);
              acceptedEditTimes[field] = remoteMs;
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
              continue;
            }
            final firstObservation =
                revisions[field.name] == null &&
                !liveJournal.any(
                  (job) =>
                      job.identity.matches(current.identity) &&
                      !mirrorOperationIds.contains(job.operationId) &&
                      job.patch.touches(field),
                ) &&
                ((current.providerStates[source] != null &&
                        !providerReturnedField(current, source, field)) ||
                    (current.providerStates[source] == null &&
                        !providerEntryFields(
                          current.source,
                          mediaKind: current.identity.mediaKind,
                        ).contains(field)));
            if (firstObservation && remoteMs > 0) {
              // A previously absent field has no local edit to supersede.
              // Another field's edit time must not turn a default into a clear.
              acceptedFields.add(field);
              acceptedEditTimes[field] = remoteMs;
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
              continue;
            }
            int localMs = _revisionEditTime(revisions[field.name]);
            for (final job in liveJournal) {
              if (revisions[field.name] == null &&
                  !mirrorOperationIds.contains(job.operationId) &&
                  job.identity.matches(incoming.identity) &&
                  job.patch.touches(field) &&
                  job.updatedAt.millisecondsSinceEpoch > localMs) {
                localMs = job.updatedAt.millisecondsSinceEpoch;
              }
            }
            if (localMs == 0 && revisions[field.name] == null) {
              localMs = current.updatedAt.millisecondsSinceEpoch;
            }
            if (remoteMs > 0 && localMs > 0 && remoteMs > localMs) {
              acceptedFields.add(field);
              acceptedEditTimes[field] = remoteMs;
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
            } else if (remoteMs <= 0 || localMs <= 0 || remoteMs == localMs) {
              needsReview = true;
              await _recordProviderReviewLocked(
                localId: localId,
                field: field.name,
                source: source,
                accountId: accountId,
                current: current,
                incoming: incoming,
                incomingEditAt: DateTime.fromMillisecondsSinceEpoch(
                  remoteMs,
                  isUtc: true,
                ),
                reason: remoteMs <= 0
                    ? 'Catalog did not provide an edit date.'
                    : localMs <= 0
                    ? 'Local edit date is unknown; review this change.'
                    : 'Different values have the same edit date.',
              );
            } else {
              await _queueCanonicalRepairLocked(
                current,
                field,
                revisions[field.name],
                source,
                accountId,
                liveJournal,
              );
              await _resolveProviderReviewsLocked(
                localId,
                field.name,
                source,
                accountId,
              );
            }
          }
          if (needsReview) pendingChanges++;
          changed = _patchSubset(changed, acceptedFields);
          // A pending proposal retains its own field edit date. An unrelated
          // write can change the catalog entry timestamp, not this field's date.
          final byEditTime = <int, Set<UserMediaField>>{};
          for (final field in changed.fields) {
            byEditTime
                .putIfAbsent(acceptedEditTimes[field]!, () => {})
                .add(field);
          }
          for (final group in byEditTime.entries) {
            safeProposals.add(
              _ReconciliationProposal(
                localId: localId,
                current: current,
                incoming: incoming,
                patch: _patchSubset(changed, group.value),
                editAt: DateTime.fromMillisecondsSinceEpoch(
                  group.key,
                  isUtc: true,
                ),
              ),
            );
          }
          continue;
        }

        // A verified newer edit is valid even when progress decreases or a
        // date is explicitly cleared. Counts do not establish data loss.
        if (changed.fields.isNotEmpty) {
          safeProposals.add(
            _ReconciliationProposal(
              localId: localId,
              current: current,
              incoming: incoming,
              patch: changed,
            ),
          );
        }
      }

      final ambiguousIds = completeSnapshot && followCatalog
          ? (await (database.select(database.libraryConflictRecords)..where(
                      (row) =>
                          row.fieldName.equals('identity') &
                          row.state.equals('open'),
                    ))
                    .get())
                .map((row) => row.localId)
                .toSet()
          : const <String>{};
      final deletionCandidates = <String>{
        if (completeSnapshot) ...previousRows.map((row) => row.localId),
        if (completeSnapshot && followCatalog)
          ...states
              .where(
                (state) =>
                    state.identity.mediaKind == mediaKind &&
                    state.identity.idFor(source) != null,
              )
              .map((state) => state.identity.localId),
      };
      for (final localId in deletionCandidates) {
        if (incomingByLocal.containsKey(localId) ||
            ambiguousIds.contains(localId)) {
          continue;
        }
        final current = statesById[localId];
        if (current == null) continue;
        final SyncJournalEntry? pending = _pendingForProvider(
          liveJournal,
          current.identity,
          source,
        );
        if (pending != null && !pending.patch.delete) continue;
        if (followCatalog) {
          statesById.remove(localId);
          final operationId = const Uuid().v7();
          await _appendOperationLocked(
            LibraryOperationDraft(
              operationId: operationId,
              localId: localId,
              originKind: LibraryOriginKind.provider,
              originId: '${source.name}:$accountId',
              intent: LibraryMutationIntent.remoteImport,
              fields: const {'membership'},
              before: {'state': current.toJson()},
              after: const {},
              targets: propagationTargets.map((target) => target.name).toSet(),
              occurredAt: now,
              title: current.mediaItem.title,
              targetAccountIds: {
                for (final target in propagationTargets)
                  if (propagationAccountIds[target] != null)
                    target.name: propagationAccountIds[target]!,
              },
            ),
          );
          if (propagationTargets.isNotEmpty) {
            liveJournal.add(
              SyncJournalEntry(
                operationId: operationId,
                identity: current.identity,
                patch: UserMediaPatch(delete: true),
                pendingTargets: propagationTargets,
                createdAt: now,
                updatedAt: now,
                targetAccountIds: propagationAccountIds,
                mediaTitle: current.mediaItem.title,
              ),
            );
          }
          await _resolveProviderReviewsLocked(
            localId,
            'membership',
            source,
            accountId,
          );
          continue;
        }
        await _recordProviderReviewLocked(
          localId: localId,
          field: 'membership',
          source: source,
          accountId: accountId,
          current: current,
          incoming: null,
          reason:
              'Missing from the complete catalog list; deletion has no edit date.',
        );
        pendingDeletions++;
        continue;
      }

      if (completeSnapshot && followCatalog) {
        final activeIds = statesById.keys.toSet();
        for (final previous in previousRows) {
          if (!incomingByLocal.containsKey(previous.localId) &&
              !activeIds.contains(previous.localId)) {
            await (database.delete(
              database.providerSnapshotRecords,
            )..where((row) => row.snapshotId.equals(previous.snapshotId))).go();
          }
        }
        final conflicts =
            await (database.select(database.libraryConflictRecords)..where(
                  (row) =>
                      row.state.equals('open') &
                      row.fieldName.isNotValue('identity'),
                ))
                .get();
        for (final conflict in conflicts) {
          if (source == TrackerSource.anilist &&
              conflict.fieldName == 'progress') {
            continue;
          }
          final scope = _jsonMap(conflict.incomingValueJson);
          final supported =
              conflict.fieldName == 'membership' ||
              providerEntryFields(
                source,
                mediaKind: mediaKind,
              ).any((field) => field.name == conflict.fieldName);
          if (supported &&
              (localIdsForKind.contains(conflict.localId) ||
                  incomingByLocal.containsKey(conflict.localId)) &&
              scope['provider'] == source.name &&
              scope['accountId'] == accountId) {
            await _markConflictResolvedLocked(conflict.conflictId);
          }
        }
      }

      // Old count-only warnings are superseded by the per-entry review above.
      if (completeSnapshot) {
        final legacyWarnings =
            await (database.select(database.libraryConflictRecords)..where(
                  (table) =>
                      table.fieldName.equals('massProviderChange') &
                      table.state.equals('open'),
                ))
                .get();
        for (final warning in legacyWarnings) {
          final scope = _jsonMap(warning.localValueJson);
          if (scope['provider'] == source.name &&
              scope['accountId'] == accountId) {
            await _markConflictResolvedLocked(warning.conflictId);
          }
        }
      }

      for (final MapEntry<String, UserMediaState> incoming
          in incomingByLocal.entries) {
        if (staleObservations.contains(incoming.key)) continue;
        await _writeFullProviderSnapshotLocked(
          localId: incoming.key,
          source: source,
          accountId: accountId,
          state: incoming.value,
          destructiveConfirmationCount: 0,
          fetchedAt: now,
          fieldEditTimesMs: observedEditTimes[incoming.key] ?? const {},
        );
      }

      List<SyncJournalEntry> nextJournal = <SyncJournalEntry>[...liveJournal];
      int importedChanges = 0;
      {
        for (final _ReconciliationProposal proposal in safeProposals) {
          final before = statesById[proposal.localId];
          UserMediaState? after;
          final int? knownTotal =
              proposal.incoming?.mediaItem.episodeCount ??
              before?.mediaItem.episodeCount;
          final bool repairsCompletedProgress =
              !readOnlyInitialImport &&
              proposal.incoming?.identity.mediaKind == 'anime' &&
              proposal.incoming?.status == AniListListStatus.completed &&
              knownTotal != null &&
              knownTotal > 0 &&
              (proposal.incoming?.progress ?? 0) < knownTotal;
          final DateTime editAt =
              proposal.editAt ??
              proposal.incoming?.providerStates[source]?.updatedAt ??
              proposal.incoming?.updatedAt ??
              now;
          final UserMediaPatch acceptedPatch = repairsCompletedProgress
              ? proposal.patch.mergedWith(
                  UserMediaPatch(
                    progress: repairsCompletedProgress ? knownTotal : null,
                  ),
                )
              : proposal.patch;
          final Set<TrackerSource> outboundTargets = <TrackerSource>{
            if (!readOnlyInitialImport) ...propagationTargets,
            if (repairsCompletedProgress) source,
          };
          if (before == null) {
            after = proposal.incoming;
            if (repairsCompletedProgress) {
              after = after!.apply(
                acceptedPatch,
                editAt,
                providerSource: source,
              );
            }
          } else {
            final ProviderUserMediaState? providerSnapshot =
                proposal.incoming?.providerStates[source];
            after = before.apply(acceptedPatch, editAt, providerSource: source);
            if (providerSnapshot != null) {
              final MediaIdentity mergedIdentity = before.identity.merge(
                proposal.incoming!.identity,
              );
              after = after.withProviderSnapshot(
                ProviderUserMediaState(
                  provider: source,
                  entryId: providerSnapshot.entryId,
                  rawStatus: providerSnapshot.rawStatus,
                  rawScore: providerSnapshot.rawScore,
                  updatedAt: providerSnapshot.updatedAt,
                  data: {
                    ...providerSnapshot.data,
                    for (final key in _canonicalProviderDataKeys(source))
                      if (after.providerStates[source]?.data.containsKey(key) ==
                          true)
                        key: after.providerStates[source]!.data[key],
                  },
                ),
                identity: mergedIdentity,
                mediaItem: _mergePresentationMetadata(
                  before.mediaItem,
                  proposal.incoming!.mediaItem,
                  mergedIdentity,
                ),
              );
            }
          }
          if (after == null) continue;
          statesById[proposal.localId] = after;
          final UserMediaPatch outboundPatch = acceptedPatch;
          final String operationId = const Uuid().v7();
          // Retire only older fields actually superseded by this catalog edit.
          for (int i = nextJournal.length - 1; i >= 0; i--) {
            final job = nextJournal[i];
            if (!job.identity.matches(after.identity) ||
                (!mirrorOperationIds.contains(job.operationId) &&
                    !foreignOperationIds.contains(job.operationId) &&
                    !job.updatedAt.isBefore(editAt)) ||
                (job.patch.delete && !(followCatalog && before == null))) {
              continue;
            }
            final remaining =
                job.patch.delete && followCatalog && before == null
                ? <UserMediaField>{}
                : job.patch.fields.difference(acceptedPatch.fields);
            if (remaining.length == job.patch.fields.length &&
                !job.patch.delete) {
              continue;
            }
            if (remaining.isEmpty) {
              nextJournal.removeAt(i);
              if (job.operationId != null) {
                await (database.update(database.outboxDeliveryRecords)..where(
                      (table) =>
                          table.operationId.equals(job.operationId!) &
                          table.target.isIn(
                            TrackerSource.values.map((source) => source.name),
                          ) &
                          table.state.isNotValue('confirmed'),
                    ))
                    .write(
                      const OutboxDeliveryRecordsCompanion(
                        state: Value('superseded'),
                        lastError: Value('Replaced by a newer catalog edit.'),
                      ),
                    );
              }
            } else {
              nextJournal[i] = SyncJournalEntry.fromJson({
                ...job.toJson(),
                'patch': _patchSubset(job.patch, remaining).toJson(),
              });
            }
          }
          // The first import must have a row BEFORE assigning its revisions.
          // Otherwise the next user action gets a null causal base on A while
          // B has already received the initial import's revision.
          await _upsertTrackingStateLocked(after);
          if (outboundTargets.isNotEmpty) {
            nextJournal = _mergeJournalMutation(
              nextJournal,
              SyncJournalEntry(
                operationId: operationId,
                identity: after.identity,
                patch: outboundPatch,
                pendingTargets: outboundTargets,
                createdAt: editAt,
                updatedAt: editAt,
                mediaTitle: after.mediaItem.title,
                targetAccountIds: <TrackerSource, String>{
                  for (final TrackerSource target in outboundTargets)
                    if (target == source)
                      target: accountId
                    else if (propagationAccountIds[target] != null)
                      target: propagationAccountIds[target]!,
                },
              ),
            );
          }
          await _appendOperationLocked(
            LibraryOperationDraft(
              operationId: operationId,
              localId: proposal.localId,
              originKind: LibraryOriginKind.provider,
              originId: '${source.name}:$accountId',
              intent: LibraryMutationIntent.remoteImport,
              fields: <String>{
                ...acceptedPatch.fields.map(
                  (UserMediaField field) => field.name,
                ),
                if (before == null) 'membership',
              },
              before: <String, dynamic>{
                if (before != null) 'state': before.toJson(),
              },
              after: <String, dynamic>{'state': after.toJson()},
              targets: outboundTargets
                  .map((TrackerSource target) => target.name)
                  .toSet(),
              occurredAt: editAt,
              editTimeVerified: editAt.millisecondsSinceEpoch > 0,
              title: after.mediaItem.title,
              targetAccountIds: <String, String>{
                for (final TrackerSource target in outboundTargets)
                  if (target == source)
                    target.name: accountId
                  else if (propagationAccountIds[target] != null)
                    target.name: propagationAccountIds[target]!,
              },
            ),
          );
          importedChanges += 1;
        }
        if (completeSnapshot) {
          await _saveTrackingMembershipLocked(
            statesById.keys.toSet(),
            tombstoneMissing: true,
          );
        }
        if (completeSnapshot || safeProposals.isNotEmpty) {
          await _writeBucketLocked(
            'tracking.journal',
            nextJournal
                .map((SyncJournalEntry value) => value.toJson())
                .toList(),
          );
        }
      }

      if (completeSnapshot) {
        accountMetadata['initialImport'] = false;
        accountMetadata['importedMediaKinds'] = ({
          ...importedKinds,
          mediaKind,
        }.toList()..sort());
        accountMetadata['lastEntryCount'] = incomingByLocal.length;
        accountMetadata['lastSyncAt'] = now.toIso8601String();
        accountMetadata['quarantined'] = false;
        await database
            .into(database.syncCursorRecords)
            .insertOnConflictUpdate(
              SyncCursorRecordsCompanion.insert(
                scope: accountScope,
                cursor: 'approved',
                metadataJson: Value<String>(jsonEncode(accountMetadata)),
                updatedAtMs: nowMs,
              ),
            );
      }
      return ProviderReconciliationResult(
        states: statesById.values.toList(growable: false),
        journal: nextJournal,
        quarantined: false,
        importedChanges: importedChanges,
        destructiveChangesPending: pendingDeletions + pendingChanges,
      );
    });
  }
}

class _ReconciliationProposal {
  const _ReconciliationProposal({
    required this.localId,
    required this.current,
    required this.patch,
    this.incoming,
    this.editAt,
  });

  final String localId;
  final UserMediaState? current;
  final UserMediaState? incoming;
  final UserMediaPatch patch;
  final DateTime? editAt;
}

SyncJournalEntry? _pendingForProvider(
  List<SyncJournalEntry> journal,
  MediaIdentity identity,
  TrackerSource source,
) {
  for (final SyncJournalEntry entry in journal.reversed) {
    if (entry.identity.matches(identity) && entry.tracks(source)) return entry;
  }
  return null;
}

Set<String> _canonicalProviderDataKeys(TrackerSource provider) =>
    switch (provider) {
      TrackerSource.anilist => const {
        'priority',
        'private',
        'hiddenFromStatusLists',
        'customLists',
        'advancedScores',
        'scoreFormat',
      },
      TrackerSource.mal => const {
        'priority',
        'rewatchValue',
        'rereadValue',
        'tags',
      },
      TrackerSource.shikimori => const {},
    };
