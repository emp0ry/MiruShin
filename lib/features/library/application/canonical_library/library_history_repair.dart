part of '../canonical_library_repository.dart';

/// Repairs the library from its own history of operations.
extension LibraryHistoryRepair on CanonicalLibraryRepository {
  /// Repairs only facts supported by existing operation history. No network
  /// read, wall-clock winner or guessed progress participates in this upgrade.
  Future<void> repairSyncConsistency() async {
    await initialize();
    await database.transaction(() async {
      final marker =
          await (database.select(database.syncCursorRecords)..where(
                (table) => table.scope.equals('migration:field-consistency.v1'),
              ))
              .getSingleOrNull();
      if (marker != null) return;
      // The historical payload can be hundreds of MB. Keep only small causal
      // edges globally and materialize rich after-states for one title at a
      // time; migration must not expand the whole audit log on the UI heap.
      final operations = await _readRevisionGraphLocked();
      final rows = await database
          .select(database.canonicalLibraryRecords)
          .get();
      final favoriteValues = await loadFavorites();
      for (final row in rows) {
        UserMediaState state = UserMediaState.fromJson(
          _jsonMap(row.canonicalStateJson),
        );
        final revisions = _jsonMap(row.fieldRevisionsJson);
        final originalFields = revisions.keys
            .where((field) => revisions[field] != null)
            .toSet();
        bool favorite = row.favorite;
        bool inLibrary = row.inLibrary;
        int? tombstonedAtMs = row.tombstonedAtMs;
        final Map<String, UserMediaState> parsedAfterStates = {};
        final rowHistory =
            await (database.select(database.libraryOperationRecords)
                  ..where((table) => table.localId.equals(row.localId))
                  ..orderBy([
                    (table) => OrderingTerm.asc(table.occurredAtMs),
                    (table) => OrderingTerm.asc(table.operationId),
                  ]))
                .get();
        final rowOperations = <String, Map<String, dynamic>>{
          for (final op in rowHistory)
            op.operationId: {
              'after': _jsonMap(op.afterJson),
              'occurredAtMs': op.occurredAtMs,
            },
        };
        // Legacy first-import operations had revisions in their history, but
        // not on their newly created canonical row. Recover matching values.
        for (final op in rowHistory) {
          final after = _jsonMap(rowOperations[op.operationId]?['after']);
          final rawState = after['state'];
          final afterState = rawState is Map
              ? parsedAfterStates.putIfAbsent(
                  op.operationId,
                  () => UserMediaState.fromJson(
                    Map<String, dynamic>.from(rawState),
                  ),
                )
              : null;
          for (final field in _jsonStringSet(op.fieldsJson)) {
            if (originalFields.contains(field)) continue;
            if (_jsonEquivalent(
              _canonicalFieldValue(
                field,
                state,
                membership: row.inLibrary,
                favorite: favorite,
              ),
              _operationFieldValue(field, after, parsedState: afterState),
            )) {
              revisions[field] = _jsonMap(op.resultingRevisionsJson)[field];
            }
          }
        }
        // A stale whole-row write changed a value without changing its field
        // revision. Restore that revision's documented value, not a snapshot.
        for (final item in revisions.entries) {
          final leaves = _revisionLeaves(item.value);
          if (leaves.length != 1) continue;
          final id = _jsonMap(leaves.single)['operationId']?.toString();
          // Merged legacy identities may still refer to an operation whose
          // local id predates the merge. Preserve that fallback without loading
          // every other title's metadata into memory.
          if (id != null && !rowOperations.containsKey(id)) {
            final referenced =
                await (database.select(database.libraryOperationRecords)
                      ..where((table) => table.operationId.equals(id)))
                    .getSingleOrNull();
            if (referenced != null) {
              rowOperations[id] = {
                'after': _jsonMap(referenced.afterJson),
                'occurredAtMs': referenced.occurredAtMs,
              };
            }
          }
          final op = rowOperations[id];
          if (op == null) continue;
          final after = _jsonMap(op['after']);
          if (item.key == 'favorite' && after['favorite'] is bool) {
            favorite = after['favorite'] as bool;
          } else if (item.key == 'membership') {
            inLibrary = after['state'] is Map;
            tombstonedAtMs = inLibrary
                ? null
                : (op['occurredAtMs'] as int? ?? row.tombstonedAtMs);
          } else {
            final field = _fieldFromPersistedName(item.key);
            final raw = after['state'];
            if (field != null &&
                field != UserMediaField.favorite &&
                raw is Map) {
              state = state.apply(
                _patchFromState(
                  parsedAfterStates.putIfAbsent(
                    id!,
                    () =>
                        UserMediaState.fromJson(Map<String, dynamic>.from(raw)),
                  ),
                  {field},
                ),
                state.updatedAt.isAfter(
                      DateTime.fromMillisecondsSinceEpoch(
                        op['occurredAtMs'] as int,
                        isUtc: true,
                      ),
                    )
                    ? state.updatedAt
                    : DateTime.fromMillisecondsSinceEpoch(
                        op['occurredAtMs'] as int,
                        isUtc: true,
                      ),
              );
            }
          }
        }
        // The legacy favorites bucket is richer than SQLite's old default
        // false column; preserve it when no revisioned favorite exists.
        if (revisions['favorite'] == null) {
          for (final value in favoriteValues) {
            if (value.identity.matches(state.identity)) {
              favorite = value.favorite;
            }
          }
        }
        await _upsertTrackingStateLocked(state);
        await (database.update(
          database.canonicalLibraryRecords,
        )..where((table) => table.localId.equals(row.localId))).write(
          CanonicalLibraryRecordsCompanion(
            inLibrary: Value(inLibrary),
            tombstonedAtMs: Value(tombstonedAtMs),
            favorite: Value(favorite),
            fieldRevisionsJson: Value(jsonEncode(revisions)),
          ),
        );
        if (revisions.containsKey('favorite') || favorite) {
          await _setFavoriteLocked(
            localId: row.localId,
            identity: state.identity,
            favorite: favorite,
            at: state.updatedAt,
            mediaItem: state.mediaItem,
          );
        }
      }
      await _refreshActiveIdsLocked();
      await _retireObsoleteConflictsLocked(operations);
      await database
          .into(database.syncCursorRecords)
          .insertOnConflictUpdate(
            SyncCursorRecordsCompanion.insert(
              scope: 'migration:field-consistency.v1',
              cursor: 'verified',
              updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
    });
  }

  Future<void> retireLegacyDiagnosticConflicts() async {
    await initialize();
    await database.transaction(() async {
      const migration = 'library.diagnostic-conflicts.v2';
      if (await hasMigration(migration)) return;
      // Catalog metadata has no user-editable conflict value. Keep these
      // audit rows but close the obsolete prompts.
      await (database.update(database.libraryConflictRecords)..where(
            (table) =>
                table.state.equals('open') & table.fieldName.equals('metadata'),
          ))
          .write(
            LibraryConflictRecordsCompanion(
              state: const Value('resolved'),
              resolvedAtMs: Value(
                DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
            ),
          );
      await _retireObsoleteConflictsLocked(
        await _readRevisionGraphLocked(),
        playbackOnly: true,
      );
      await markMigrationComplete(migration);
    });
  }

  Future<void> _retireObsoleteConflictsLocked(
    Map<String, Map<String, dynamic>> operations, {
    bool playbackOnly = false,
  }) async {
    final conflicts =
        await (database.select(database.libraryConflictRecords)
              ..where(
                (table) =>
                    table.state.equals('open') &
                    (playbackOnly
                        ? table.fieldName.equals('episodeProgress')
                        : const Constant(true)),
              )
              ..orderBy([(table) => OrderingTerm.asc(table.createdAtMs)]))
            .get();
    final seen = <(String, String, String?)>{};
    final seenPlayback = <(String, String)>{};
    for (final conflict in conflicts) {
      final row =
          await (database.select(database.canonicalLibraryRecords)
                ..where((table) => table.localId.equals(conflict.localId)))
              .getSingleOrNull();
      if (row == null) continue;
      Object? revision = _jsonMap(row.fieldRevisionsJson)[conflict.fieldName];
      final incoming = operations[conflict.incomingOperationId];
      if (incoming != null && !incoming.containsKey('after')) {
        final operation =
            await (database.selectOnly(database.libraryOperationRecords)
                  ..addColumns([database.libraryOperationRecords.afterJson])
                  ..where(
                    database.libraryOperationRecords.operationId.equals(
                      conflict.incomingOperationId!,
                    ),
                  ))
                .getSingleOrNull();
        if (operation != null) {
          incoming['after'] = _jsonMap(
            operation.read(database.libraryOperationRecords.afterJson),
          );
        }
      }
      final state = UserMediaState.fromJson(_jsonMap(row.canonicalStateJson));
      final legacyIncoming = _jsonMap(conflict.incomingValueJson);
      final incomingAfter = incoming != null
          ? _jsonMap(incoming['after'])
          : <String, dynamic>{
              if (legacyIncoming.containsKey('identity'))
                'state': legacyIncoming,
              if (legacyIncoming['favorite'] is bool)
                'favorite': legacyIncoming['favorite'],
              if (legacyIncoming['episode'] is Map)
                'episode': legacyIncoming['episode'],
            };
      Object? currentValue = _canonicalFieldValue(
        conflict.fieldName,
        state,
        membership: row.inLibrary,
        favorite: row.favorite,
      );
      if (conflict.fieldName == 'episodeProgress' &&
          incomingAfter['episode'] is Map) {
        final checkpoint = _jsonMap(incomingAfter['episode']);
        final episodeKey = _episodeRevisionKey(checkpoint);
        // An old database may only have a title-wide checkpoint revision.
        // Its timestamp says nothing about this particular episode.
        revision = _jsonMap(row.fieldRevisionsJson)[episodeKey];
        final episode =
            await (database.select(database.episodeStateRecords)..where(
                  (table) => table.episodeStateId.equals(
                    '${row.localId}:${(checkpoint['watchCycle'] as num?)?.toInt() ?? 0}:${(checkpoint['season'] as num?)?.toInt() ?? 1}:${(checkpoint['episode'] as num?)?.toDouble() ?? 1}',
                  ),
                ))
                .getSingleOrNull();
        currentValue = episode == null
            ? null
            : _episodeCheckpointValue(_episodeRowCheckpoint(episode));
      }
      final sameValue =
          (incoming != null ||
              legacyIncoming.containsKey('identity') ||
              (conflict.fieldName == 'favorite' &&
                  legacyIncoming['favorite'] is bool) ||
              legacyIncoming['episode'] is Map) &&
          (_fieldFromPersistedName(conflict.fieldName) != null ||
              conflict.fieldName == 'episodeProgress') &&
          _jsonEquivalent(
            currentValue,
            _operationFieldValue(conflict.fieldName, incomingAfter),
          );
      final obsolete =
          conflict.incomingOperationId != null &&
          _revisionDescendsFrom(
            revision,
            conflict.incomingOperationId!,
            conflict.fieldName,
            operations,
          );
      final staleProvider =
          (incoming?['originKind'] ??
                  _jsonMap(legacyIncoming['__incomingRevision'])['origin']) ==
              'provider' &&
          _revisionOrigins(revision).any((v) => v == 'user' || v == 'undo');
      final duplicate =
          conflict.incomingOperationId != null &&
          !seen.add((
            conflict.localId,
            conflict.fieldName,
            conflict.incomingOperationId,
          ));
      final playbackValue =
          conflict.fieldName == 'episodeProgress' && currentValue != null
          ? _episodeCheckpointValue(incomingAfter['episode'])
          : null;
      final incomingPlaybackRevision = legacyIncoming['__incomingRevision'];
      final currentTime = _verifiedPlaybackEditTime(revision);
      final incomingTime = _verifiedPlaybackEditTime(incomingPlaybackRevision);
      final olderPlayback =
          playbackValue != null &&
          incomingTime > 0 &&
          currentTime > incomingTime;
      final retire =
          sameValue || obsolete || staleProvider || duplicate || olderPlayback;
      final duplicatePlayback =
          !retire &&
          playbackValue != null &&
          !seenPlayback.add((conflict.localId, jsonEncode(playbackValue)));
      if (retire || duplicatePlayback) {
        await (database.update(database.libraryConflictRecords)
              ..where((table) => table.conflictId.equals(conflict.conflictId)))
            .write(
              LibraryConflictRecordsCompanion(
                state: const Value('resolved'),
                resolvedAtMs: Value(
                  DateTime.now().toUtc().millisecondsSinceEpoch,
                ),
              ),
            );
      }
    }
  }
}

int _verifiedPlaybackEditTime(Object? revision) =>
    _revisionLeaves(revision).fold<int>(0, (latest, leaf) {
      final data = _jsonMap(leaf);
      final at =
          data['editTimeVerified'] == true &&
              const {'player', 'user', 'undo'}.contains(data['origin'])
          ? (data['occurredAtMs'] as num?)?.toInt() ?? 0
          : 0;
      return at > latest ? at : latest;
    });

bool _revisionDescendsFrom(
  Object? revision,
  String ancestor,
  String field,
  Map<String, Map<String, dynamic>> operations,
) {
  final pending = _revisionLeaves(revision)
      .map((v) => _jsonMap(v)['operationId']?.toString())
      .whereType<String>()
      .toList();
  final visited = <String>{};
  while (pending.isNotEmpty) {
    final id = pending.removeLast();
    if (!visited.add(id)) continue;
    if (id == ancestor) return true;
    final base = _jsonMap(operations[id]?['baseRevisions'])[field];
    pending.addAll(
      _revisionLeaves(
        base,
      ).map((v) => _jsonMap(v)['operationId']?.toString()).whereType<String>(),
    );
  }
  return false;
}

Object? _operationFieldValue(
  String field,
  Map<String, dynamic> operation, {
  UserMediaState? parsedState,
}) {
  if (field == 'favorite') return operation['favorite'];
  if (field == 'episodeProgress') {
    return _episodeCheckpointValue(operation['episode']);
  }
  final raw = operation['state'];
  final state =
      parsedState ??
      (raw is Map
          ? UserMediaState.fromJson(Map<String, dynamic>.from(raw))
          : null);
  return _canonicalFieldValue(
    field,
    state,
    membership: state != null,
    favorite: false,
  );
}
