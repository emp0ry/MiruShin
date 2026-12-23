part of '../canonical_library_repository.dart';

/// What each account was last known to hold.
extension LibraryProviderSnapshots on CanonicalLibraryRepository {
  Future<void> _upsertProviderSnapshotLocked({
    required String localId,
    required String accountId,
    required ProviderUserMediaState snapshot,
    required bool completeSnapshot,
  }) async {
    final String raw = jsonEncode(snapshot.toJson());
    final String id = '${snapshot.provider.name}:$accountId:$localId';
    await database
        .into(database.providerSnapshotRecords)
        .insertOnConflictUpdate(
          ProviderSnapshotRecordsCompanion.insert(
            snapshotId: id,
            localId: localId,
            provider: snapshot.provider.name,
            accountId: accountId,
            providerEntryId: Value<int?>(snapshot.entryId),
            normalizedJson: raw,
            rawJson: raw,
            contentHash: sha256.convert(utf8.encode(raw)).toString(),
            fetchedAtMs: (snapshot.updatedAt ?? DateTime.now())
                .toUtc()
                .millisecondsSinceEpoch,
            completeSnapshot: completeSnapshot,
          ),
        );
  }

  Future<void> _writeFullProviderSnapshotLocked({
    required String localId,
    required TrackerSource source,
    required String accountId,
    required UserMediaState state,
    required int destructiveConfirmationCount,
    required DateTime fetchedAt,
    Map<String, int> fieldEditTimesMs = const {},
  }) async {
    final fields = providerEntryFields(
      source,
      mediaKind: state.identity.mediaKind,
    );
    final fresh = fields
        .where((field) => providerReturnedField(state, source, field))
        .toSet();
    final previousRow =
        await (database.select(database.providerSnapshotRecords)..where(
              (table) =>
                  table.snapshotId.equals('${source.name}:$accountId:$localId'),
            ))
            .getSingleOrNull();
    final previous = previousRow == null
        ? null
        : _providerStateFromSnapshot(previousRow);
    final known = previous == null
        ? <UserMediaField>{}
        : fields
              .where(
                (field) =>
                    _providerPreviouslyObservedField(previous, source, field),
              )
              .toSet();
    // Preserve previously observed values across partial responses, but keep
    // their freshness separate so delivery waits for a current observation.
    if (previous != null) {
      state = state.apply(
        _patchFromState(previous, known.difference(fresh)),
        state.updatedAt,
        providerSource: source,
      );
    }
    final json = state.toJson();
    final providerJson = Map<String, dynamic>.from(
      (json['providerStates'] as Map)[source.name] as Map? ?? {},
    );
    providerJson['provider'] = source.name;
    providerJson['data'] = <String, dynamic>{
      ...?providerJson['data'] as Map?,
      'presentFields': fresh.map((field) => field.name).toList(),
      'knownFields': {...known, ...fresh}.map((field) => field.name).toList(),
      'fieldEditTimesMs': <String, int>{
        for (final field in {...known, ...fresh})
          field.name:
              fieldEditTimesMs[field.name] ??
              (fresh.contains(field)
                  ? _providerFieldEditTime(state, previous, source, field)
                  : _providerFieldEditTime(previous!, previous, source, field)),
      },
    };
    json['providerStates'] = <String, dynamic>{
      ...json['providerStates'] as Map,
      source.name: providerJson,
    };
    state = UserMediaState.fromJson(json);
    final String normalized = jsonEncode(state.toJson());
    final ProviderUserMediaState? providerState = state.providerStates[source];
    final String raw = jsonEncode(providerState?.toJson() ?? state.toJson());
    await database
        .into(database.providerSnapshotRecords)
        .insertOnConflictUpdate(
          ProviderSnapshotRecordsCompanion.insert(
            snapshotId: '${source.name}:$accountId:$localId',
            localId: localId,
            provider: source.name,
            accountId: accountId,
            providerEntryId: Value<int?>(providerState?.entryId),
            normalizedJson: normalized,
            rawJson: raw,
            contentHash: _stateHash(state),
            fetchedAtMs: fetchedAt.millisecondsSinceEpoch,
            completeSnapshot: true,
            destructiveConfirmationCount: Value<int>(
              destructiveConfirmationCount,
            ),
          ),
        );
  }

  Future<Map<String, dynamic>> loadProviderFieldCache(
    String provider,
    String accountId,
    String kind,
  ) async {
    await initialize();
    final row =
        await (database.select(database.legacyBucketRecords)..where(
              (table) => table.bucket.equals(
                'provider-fields:$provider:$accountId:$kind',
              ),
            ))
            .getSingleOrNull();
    return _jsonMap(row?.valueJson);
  }

  Future<void> saveProviderFieldCache(
    String provider,
    String accountId,
    String kind,
    Map<String, dynamic> fields,
  ) => _writeBucket('provider-fields:$provider:$accountId:$kind', fields);

  /// One-time best-effort recovery of the pre-v2 title-coalesced queue. Old
  /// SQLite operation/outbox rows are authoritative when they still exist;
  /// otherwise the old journal remains intact and is read back before write.
  Future<void> _resolveProviderReviewsLocked(
    String localId,
    String field,
    TrackerSource source,
    String accountId,
  ) async {
    final rows =
        await (database.select(database.libraryConflictRecords)..where(
              (table) =>
                  table.localId.equals(localId) &
                  table.fieldName.equals(field) &
                  table.state.equals('open'),
            ))
            .get();
    for (final row in rows) {
      final value = _jsonMap(row.incomingValueJson);
      if (value['provider'] == source.name && value['accountId'] == accountId) {
        await _markConflictResolvedLocked(row.conflictId);
      }
    }
  }

  Future<void> _recordProviderReviewLocked({
    required String localId,
    required String field,
    required TrackerSource source,
    required String accountId,
    required UserMediaState? current,
    required UserMediaState? incoming,
    required String reason,
    DateTime? incomingEditAt,
  }) async {
    final rows =
        await (database.select(database.libraryConflictRecords)..where(
              (table) =>
                  table.localId.equals(localId) &
                  table.fieldName.equals(field) &
                  table.state.equals('open'),
            ))
            .get();
    final canonical = await (database.select(
      database.canonicalLibraryRecords,
    )..where((table) => table.localId.equals(localId))).getSingleOrNull();
    final localMs = _revisionEditTime(
      _jsonMap(canonical?.fieldRevisionsJson)[field],
    );
    final value = <String, dynamic>{
      'provider': source.name,
      'accountId': accountId,
      'reason': reason,
      'title': incoming?.mediaItem.title ?? current?.mediaItem.title,
      if (incoming != null) 'state': incoming.toJson(),
      'editAt':
          (incomingEditAt ??
                  incoming?.providerStates[source]?.updatedAt ??
                  incoming?.updatedAt)
              ?.toIso8601String(),
      if (localMs > 0)
        'localEditAt': DateTime.fromMillisecondsSinceEpoch(
          localMs,
          isUtc: true,
        ).toIso8601String(),
      if (incoming != null) 'catalogIds': incoming.identity.toJson(),
    };
    final existing = rows.where((row) {
      final scope = _jsonMap(row.incomingValueJson);
      return scope['provider'] == source.name &&
          scope['accountId'] == accountId;
    }).firstOrNull;
    if (existing != null) {
      await (database.update(
        database.libraryConflictRecords,
      )..where((table) => table.conflictId.equals(existing.conflictId))).write(
        LibraryConflictRecordsCompanion(
          localValueJson: Value(jsonEncode({'state': current?.toJson()})),
          incomingValueJson: Value(jsonEncode(value)),
        ),
      );
      return;
    }
    await database
        .into(database.libraryConflictRecords)
        .insert(
          LibraryConflictRecordsCompanion.insert(
            conflictId: _uuid.v7(),
            localId: localId,
            fieldName: field,
            localValueJson: jsonEncode({'state': current?.toJson()}),
            incomingValueJson: jsonEncode(value),
            createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
  }

  Future<void> _advanceConfirmedProviderSnapshotLocked(
    LibraryOperationRecord operation,
    TrackerSource provider,
    String accountId,
  ) async {
    final snapshot =
        await (database.select(database.providerSnapshotRecords)..where(
              (table) =>
                  table.localId.equals(operation.localId) &
                  table.provider.equals(provider.name) &
                  table.accountId.equals(accountId),
            ))
            .getSingleOrNull();
    if (snapshot == null) return;
    final after = _jsonMap(operation.afterJson)['state'];
    if (after is! Map) {
      return; // Removal is verified by the next complete snapshot.
    }
    final intended = UserMediaState.fromJson(Map<String, dynamic>.from(after));
    final previous = _providerStateFromSnapshot(snapshot);
    if (previous == null) return;
    final supported = _providerPatchBetween(null, intended, provider).fields;
    final fields =
        _jsonStringSet(
            operation.fieldsJson,
          ).map(_fieldFromPersistedName).whereType<UserMediaField>().toSet()
          ..retainAll(supported);
    if (fields.isEmpty) return;
    UserMediaPatch patch = _patchFromState(intended, fields);
    if (provider != TrackerSource.anilist &&
        fields.contains(UserMediaField.score)) {
      patch = patch.mergedWith(
        UserMediaPatch(
          score: integerProviderScore(intended.score ?? 0).toDouble(),
        ),
      );
    }
    final projected = previous.apply(
      patch,
      previous.updatedAt,
      providerSource: provider,
    );
    // Read-back proved these fields were delivered to THIS account. Advance
    // its comparison baseline so the provider's rounded score/status echo is
    // not imported as a fresh manual action on the next background pass.
    await (database.update(
      database.providerSnapshotRecords,
    )..where((table) => table.snapshotId.equals(snapshot.snapshotId))).write(
      ProviderSnapshotRecordsCompanion(
        normalizedJson: Value(jsonEncode(projected.toJson())),
        contentHash: Value(_stateHash(projected)),
        destructiveConfirmationCount: const Value(0),
      ),
    );
  }
}

int _providerFieldEditTime(
  UserMediaState incoming,
  UserMediaState? previous,
  TrackerSource source,
  UserMediaField field,
) {
  final incomingMs =
      (incoming.providerStates[source]?.updatedAt ?? incoming.updatedAt)
          .toUtc()
          .millisecondsSinceEpoch;
  if (previous == null ||
      !_providerPreviouslyObservedField(previous, source, field) ||
      !providerConfirmsPatch(
        _patchFromState(previous, {field}),
        incoming,
        source,
      )) {
    return incomingMs;
  }
  final times = _jsonMap(
    previous.providerStates[source]?.data['fieldEditTimesMs'],
  );
  final previousMs =
      (times[field.name] as num?)?.toInt() ??
      (previous.providerStates[source]?.updatedAt ?? previous.updatedAt)
          .toUtc()
          .millisecondsSinceEpoch;
  // An undated observation can later acquire verified evidence. A known date
  // must not advance merely because some other field was written.
  return previousMs <= 0 && incomingMs > 0 ? incomingMs : previousMs;
}

UserMediaState? _providerStateFromSnapshot(ProviderSnapshotRecord row) {
  if (row.contentHash == '__missing__') return null;
  try {
    final Object? decoded = jsonDecode(row.normalizedJson);
    return decoded is Map<String, dynamic>
        ? UserMediaState.fromJson(decoded)
        : null;
  } on Object {
    return null;
  }
}

String _stateHash(UserMediaState state) => sha256
    .convert(
      utf8.encode(
        jsonEncode({
          for (final field in providerEntryFields(
            state.source,
            mediaKind: state.identity.mediaKind,
          ))
            if (providerReturnedField(state, state.source, field))
              field.name: providerFieldValue(state, field),
        }),
      ),
    )
    .toString();

UserMediaPatch _providerPatchBetween(
  UserMediaState? previous,
  UserMediaState incoming,
  TrackerSource source,
) {
  final changed =
      providerEntryFields(source, mediaKind: incoming.identity.mediaKind)
          .where(
            (field) =>
                providerReturnedField(incoming, source, field) &&
                (previous == null ||
                    !_providerPreviouslyObservedField(
                      previous,
                      source,
                      field,
                    ) ||
                    !_jsonEquivalent(
                      _canonicalFieldValue(
                        field.name,
                        previous,
                        membership: true,
                        favorite: false,
                      ),
                      _canonicalFieldValue(
                        field.name,
                        incoming,
                        membership: true,
                        favorite: false,
                      ),
                    )),
          )
          .toSet();
  return _patchFromState(incoming, changed);
}

bool _providerPreviouslyObservedField(
  UserMediaState state,
  TrackerSource source,
  UserMediaField field,
) {
  final known = state.providerStates[source]?.data['knownFields'];
  return known is List
      ? known.contains(field.name)
      : providerReturnedField(state, source, field);
}
