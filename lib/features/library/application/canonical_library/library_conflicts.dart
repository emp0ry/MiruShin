part of '../canonical_library_repository.dart';

/// Conflicts between the library and the connected accounts.
extension LibraryConflicts on CanonicalLibraryRepository {
  Stream<({bool pending, bool blocked, CanonicalLibraryConflict? conflict})>
  watchAniListProgressSync(String mediaId) async* {
    await initialize();
    yield* database
        .customSelect(
          '''
      WITH media(local_id) AS (
        SELECT COALESCE((SELECT local_id FROM media_alias_records WHERE alias = ?), ?)
      )
      SELECT media.local_id, COALESCE((
        SELECT d.state FROM library_operation_records AS op
        JOIN outbox_delivery_records AS d ON d.operation_id = op.operation_id
        WHERE op.local_id = media.local_id AND d.target = 'anilist'
          AND d.state IN ('pending', 'sending', 'retry', 'delivered', 'blocked')
          AND EXISTS (SELECT 1 FROM json_each(op.fields_json) WHERE value = 'progress')
        ORDER BY op.occurred_at_ms DESC, op.operation_id DESC LIMIT 1
      ), '') AS delivery_state FROM media
      ''',
          variables: [Variable<String>(mediaId), Variable<String>(mediaId)],
          readsFrom: {
            database.mediaAliasRecords,
            database.libraryOperationRecords,
            database.outboxDeliveryRecords,
            database.libraryConflictRecords,
          },
        )
        .watchSingle()
        .asyncMap((result) async {
          final localId = result.read<String>('local_id');
          final deliveryState = result.read<String>('delivery_state');
          final rows =
              await (database.select(database.libraryConflictRecords)
                    ..where(
                      (table) =>
                          table.localId.equals(localId) &
                          table.state.equals('open') &
                          table.fieldName.equals('progress'),
                    )
                    ..orderBy([
                      (table) => OrderingTerm.desc(table.createdAtMs),
                    ]))
                  .get();
          final conflict = rows
              .where(
                (row) =>
                    _jsonMap(row.incomingValueJson)['provider'] == 'anilist',
              )
              .firstOrNull;
          return (
            pending: deliveryState.isNotEmpty,
            blocked: deliveryState == 'blocked',
            conflict: conflict == null
                ? null
                : CanonicalLibraryConflict(
                    conflictId: conflict.conflictId,
                    localId: localId,
                    fieldName: conflict.fieldName,
                    localValue: _decodeJsonValue(conflict.localValueJson),
                    incomingValue: _publicConflictValue(
                      conflict.incomingValueJson,
                    ),
                    createdAt: DateTime.fromMillisecondsSinceEpoch(
                      conflict.createdAtMs,
                      isUtc: true,
                    ),
                    state: conflict.state,
                  ),
          );
        });
  }

  Stream<List<CanonicalLibraryConflict>> watchConflicts() {
    final query = database.select(database.libraryConflictRecords)
      ..where((LibraryConflictRecords table) => table.state.equals('open'))
      ..orderBy(<OrderClauseGenerator<LibraryConflictRecords>>[
        (LibraryConflictRecords table) => OrderingTerm.desc(table.createdAtMs),
      ]);
    return database.trackReadStream(query.watch()).asyncMap((rows) async {
      final media = rows.isEmpty
          ? const <CanonicalMediaRecord>[]
          : await (database.select(database.canonicalMediaRecords)..where(
                  (table) => table.localId.isIn(rows.map((row) => row.localId)),
                ))
                .get();
      final titles = {
        for (final row in media)
          row.localId: _jsonMap(row.mediaJson)['title']?.toString(),
      };
      return rows
          .map(
            (LibraryConflictRecord row) => CanonicalLibraryConflict(
              conflictId: row.conflictId,
              localId: row.localId,
              fieldName: row.fieldName,
              localValue: _decodeJsonValue(row.localValueJson),
              incomingValue: _publicConflictValue(row.incomingValueJson),
              createdAt: DateTime.fromMillisecondsSinceEpoch(
                row.createdAtMs,
                isUtc: true,
              ),
              state: row.state,
              title: titles[row.localId],
            ),
          )
          .toList(growable: false);
    });
  }

  /// A conflicting stale-device operation must not be sent to a tracker while
  /// the user is deciding which field value to keep.
  Future<Set<String>> unresolvedConflictLocalOperationIds() async {
    await initialize();
    final List<LibraryConflictRecord> rows =
        await (database.select(database.libraryConflictRecords)..where(
              (LibraryConflictRecords table) =>
                  table.state.equals('open') &
                  table.fieldName.isNotValue('episodeProgress') &
                  table.fieldName.isNotValue('metadata') &
                  table.localOperationId.isNotNull(),
            ))
            .get();
    return rows
        .map((LibraryConflictRecord row) => row.localOperationId)
        .whereType<String>()
        .where((String id) => id.isNotEmpty)
        .toSet();
  }

  Future<Set<(String, TrackerSource)>> unresolvedProviderDeliveryBlocks(
    Map<TrackerSource, String> accounts,
  ) async {
    await initialize();
    final rows =
        await (database.select(database.libraryConflictRecords)..where(
              (table) =>
                  table.state.equals('open') &
                  table.fieldName.isNotValue('episodeProgress') &
                  table.fieldName.isNotValue('metadata'),
            ))
            .get();
    final result = <(String, TrackerSource)>{};
    for (final row in rows) {
      final value = _jsonMap(row.incomingValueJson);
      if (value['provider'] is String) {
        final provider = TrackerSource.fromName(value['provider'] as String);
        if (accounts[provider] == value['accountId']) {
          result.add((row.localId, provider));
        }
      } else if (row.fieldName == 'identity') {
        final matches = _dynamicStringSet(_decodeJsonValue(row.localValueJson));
        for (final id in {...matches, row.localId}) {
          for (final provider in accounts.keys) {
            result.add((id, provider));
          }
        }
      }
    }
    return result;
  }

  Future<String?> _resolveEpisodeConflictLocked(
    LibraryConflictRecord conflict, {
    required bool takeIncoming,
  }) async {
    final incoming = _jsonMap(conflict.incomingValueJson);
    final operation = conflict.incomingOperationId == null
        ? null
        : await (database.select(database.libraryOperationRecords)..where(
                (table) =>
                    table.operationId.equals(conflict.incomingOperationId!),
              ))
              .getSingleOrNull();
    final rawCheckpoint =
        incoming['episode'] ?? _jsonMap(operation?.afterJson)['episode'];
    if (rawCheckpoint is! Map) {
      await _markConflictResolvedLocked(conflict.conflictId);
      return null;
    }
    final checkpoint = Map<String, dynamic>.from(rawCheckpoint);
    final cycle = (checkpoint['watchCycle'] as num?)?.toInt() ?? 0;
    final season = (checkpoint['season'] as num?)?.toInt() ?? 1;
    final episode = (checkpoint['episode'] as num?)?.toDouble() ?? 1;
    final previous =
        await (database.select(database.episodeStateRecords)..where(
              (table) => table.episodeStateId.equals(
                '${conflict.localId}:$cycle:$season:$episode',
              ),
            ))
            .getSingleOrNull();
    final selected = takeIncoming
        ? checkpoint
        : previous == null
        ? null
        : _episodeRowCheckpoint(previous);
    if (selected == null) {
      await _markConflictResolvedLocked(conflict.conflictId);
      return null;
    }
    final now = DateTime.now().toUtc();
    await _writeReceivedEpisodeCheckpointLocked(
      conflict.localId,
      selected,
      now,
      previous,
    );
    final id = await _appendOperationLocked(
      LibraryOperationDraft(
        localId: conflict.localId,
        originKind: LibraryOriginKind.user,
        intent: LibraryMutationIntent.progress,
        fields: const {'episodeProgress'},
        before: {
          if (previous != null) 'episode': _episodeRowCheckpoint(previous),
        },
        after: {'episode': selected},
        targets: const <String>{},
        occurredAt: now,
        baseRevisionAlternatives: {
          'episodeProgress': [
            incoming['__incomingRevision'] ??
                _jsonMap(operation?.resultingRevisionsJson)['episodeProgress'],
          ],
        },
      ),
    );
    await _markConflictResolvedLocked(conflict.conflictId);
    return id;
  }

  Future<void> _markConflictResolvedLocked(String conflictId) async {
    await (database.update(database.libraryConflictRecords)..where(
          (LibraryConflictRecords table) => table.conflictId.equals(conflictId),
        ))
        .write(
          LibraryConflictRecordsCompanion(
            state: const Value<String>('resolved'),
            resolvedAtMs: Value<int>(
              DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          ),
        );
  }
}

Object? _publicConflictValue(String source) {
  final Object? decoded = _decodeJsonValue(source);
  if (decoded is! Map) return decoded;
  if (decoded['__deleted'] == true) return null;
  return <String, dynamic>{
    for (final MapEntry<dynamic, dynamic> entry in decoded.entries)
      if (!'${entry.key}'.startsWith('__')) '${entry.key}': entry.value,
  };
}

UserMediaState? _stateFromConflictJson(String source) {
  final Object? decoded = _decodeJsonValue(source);
  if (decoded is! Map) return null;
  if (decoded['__deleted'] == true) return null;
  if (decoded.containsKey('state')) {
    final state = decoded['state'];
    return state is Map
        ? UserMediaState.fromJson(Map<String, dynamic>.from(state))
        : null;
  }
  if (decoded.containsKey('provider') && !decoded.containsKey('identity')) {
    return null;
  }
  try {
    return UserMediaState.fromJson(Map<String, dynamic>.from(decoded));
  } on Object {
    return null;
  }
}
