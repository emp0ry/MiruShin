part of '../canonical_library_repository.dart';

/// List entries and favorites as they are now.
extension LibraryStates on CanonicalLibraryRepository {
  Future<List<UserMediaState>> loadTrackingStates() async {
    await initialize();
    final List<CanonicalLibraryRecord> rows =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) => table.inLibrary.equals(true),
            ))
            .get();
    return _decodeTrackingRows(rows);
  }

  Future<List<UserMediaState>> _decodeTrackingRows(
    List<CanonicalLibraryRecord> rows,
  ) => _trackingStateDecoder.decode([
    for (final row in rows) (row.localId, row.canonicalStateJson),
  ]);

  Future<UserMediaState?> _trackingStateForIdentityLocked(
    MediaIdentity identity,
  ) async {
    final id = await _localIdForIdentityLocked(identity);
    if (id == null) return null;
    final row =
        await (database.select(database.canonicalLibraryRecords)..where(
              (table) =>
                  table.localId.equals(id) & table.inLibrary.equals(true),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    final state = (await _decodeTrackingRows([row])).firstOrNull;
    return state?.identity.mediaKind == identity.mediaKind ? state : null;
  }

  Future<void> saveTrackingStates(List<UserMediaState> states) async {
    await initialize();
    await database.transaction(
      () => _saveTrackingStatesLocked(states, tombstoneMissing: true),
    );
  }

  Future<void> upsertLocalState(
    UserMediaState state, {
    LibraryOriginKind originKind = LibraryOriginKind.user,
    LibraryMutationIntent intent = LibraryMutationIntent.edit,
    Set<String> fields = const <String>{'status'},
    Set<String> targets = const <String>{},
  }) async {
    await initialize();
    await database.transaction(() async {
      final UserMediaState? before = await _trackingStateForIdentityLocked(
        state.identity,
      );
      final String localId = await _upsertTrackingStateLocked(state);
      final UserMediaState stored = state.withIdentity(
        MediaIdentity(
          localId: localId,
          kind: state.identity.mediaKind,
          anilistId: state.identity.anilistId,
          malId: state.identity.malId,
          shikimoriId: state.identity.shikimoriId,
        ),
      );
      final Set<String> stateIds = (await _readBucketLocked(
        'tracking.stateIds',
      )).whereType<String>().toSet()..add(localId);
      await _writeBucketLocked('tracking.stateIds', stateIds.toList()..sort());
      await _appendOperationLocked(
        LibraryOperationDraft(
          localId: localId,
          originKind: originKind,
          intent: before == null ? LibraryMutationIntent.add : intent,
          fields: fields,
          before: <String, dynamic>{
            if (before != null) 'state': before.toJson(),
          },
          after: <String, dynamic>{'state': stored.toJson()},
          targets: targets,
          occurredAt: state.updatedAt.toUtc(),
          title: state.mediaItem.title,
        ),
      );
    });
  }

  Future<void> removeLocalState(
    MediaIdentity identity, {
    Set<String> targets = const <String>{},
  }) async {
    await initialize();
    await database.transaction(() async {
      final UserMediaState? before = await _trackingStateForIdentityLocked(
        identity,
      );
      if (before == null) return;
      final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await (database.update(database.canonicalLibraryRecords)..where(
            (CanonicalLibraryRecords table) =>
                table.localId.equals(before.identity.localId),
          ))
          .write(
            CanonicalLibraryRecordsCompanion(
              inLibrary: const Value<bool>(false),
              tombstonedAtMs: Value<int>(now),
              updatedAtMs: Value<int>(now),
            ),
          );
      final Set<String> stateIds = (await _readBucketLocked(
        'tracking.stateIds',
      )).whereType<String>().toSet()..remove(before.identity.localId);
      await _writeBucketLocked('tracking.stateIds', stateIds.toList()..sort());
      await _appendOperationLocked(
        LibraryOperationDraft(
          localId: before.identity.localId,
          originKind: LibraryOriginKind.user,
          intent: LibraryMutationIntent.remove,
          fields: const <String>{'membership'},
          before: <String, dynamic>{'state': before.toJson()},
          after: const <String, dynamic>{},
          targets: targets,
          occurredAt: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
          title: before.mediaItem.title,
        ),
      );
    });
  }

  Future<void> _saveTrackingStatesLocked(
    List<UserMediaState> states, {
    required bool tombstoneMissing,
  }) async {
    final Set<String> nextIds = <String>{};
    for (final UserMediaState state in states) {
      final String localId = await _upsertTrackingStateLocked(state);
      nextIds.add(localId);
    }

    await _saveTrackingMembershipLocked(
      nextIds,
      tombstoneMissing: tombstoneMissing,
    );
  }

  Future<void> _saveTrackingMembershipLocked(
    Set<String> nextIds, {
    required bool tombstoneMissing,
  }) async {
    if (tombstoneMissing) {
      final Set<String> previousIds = (await _readBucketLocked(
        'tracking.stateIds',
      )).whereType<String>().toSet();
      final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
      for (final String removed in previousIds.difference(nextIds)) {
        await (database.update(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) => table.localId.equals(removed),
            ))
            .write(
              CanonicalLibraryRecordsCompanion(
                inLibrary: const Value<bool>(false),
                tombstonedAtMs: Value<int>(now),
                updatedAtMs: Value<int>(now),
              ),
            );
      }
    }
    await _writeBucketLocked('tracking.stateIds', nextIds.toList()..sort());
  }

  Future<String> _upsertTrackingStateLocked(UserMediaState state) async {
    final String localId = await _resolveOrCreateMediaLocked(
      identity: state.identity,
      mediaItem: state.mediaItem,
    );
    final MediaIdentity identity = MediaIdentity(
      localId: localId,
      kind: state.identity.mediaKind,
      anilistId: state.identity.anilistId,
      malId: state.identity.malId,
      shikimoriId: state.identity.shikimoriId,
    );
    UserMediaState canonical = state.withIdentity(identity);
    final CanonicalMediaRecord? canonicalMediaRow =
        await (database.select(database.canonicalMediaRecords)..where(
              (CanonicalMediaRecords table) => table.localId.equals(localId),
            ))
            .getSingleOrNull();
    if (canonicalMediaRow != null) {
      try {
        canonical = canonical.withMediaItem(
          MediaItem.fromJson(_jsonMap(canonicalMediaRow.mediaJson)),
        );
      } on Object {
        // Keep the incoming render metadata if the cached row is corrupt.
      }
    }
    final int createdAt = canonical.createdAt.toUtc().millisecondsSinceEpoch;
    final int updatedAt = canonical.updatedAt.toUtc().millisecondsSinceEpoch;
    final int? scoreRaw = canonical.score == null
        ? null
        : (canonical.score! * 10).round().clamp(0, 100);
    String? stateScoreFormat;
    for (final ProviderUserMediaState provider
        in canonical.providerStates.values) {
      final String candidate = '${provider.data['scoreFormat'] ?? ''}'.trim();
      if (candidate.isNotEmpty) {
        stateScoreFormat = candidate;
        break;
      }
    }
    final CanonicalLibraryRecord? existing =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) => table.localId.equals(localId),
            ))
            .getSingleOrNull();

    if (existing?.inLibrary == true &&
        existing!.canonicalStateJson == jsonEncode(canonical.toJson())) {
      return localId;
    }
    await database
        .into(database.canonicalLibraryRecords)
        .insertOnConflictUpdate(
          CanonicalLibraryRecordsCompanion.insert(
            localId: localId,
            status: canonical.status.name,
            progress: Value<int>(canonical.progress),
            progressVolumes: Value<int>(canonical.progressVolumes),
            repeatCount: Value<int>(canonical.repeat),
            favorite: Value<bool>(existing?.favorite ?? false),
            scoreRaw: Value<int?>(scoreRaw),
            scoreFormat: Value<String?>(
              stateScoreFormat ?? existing?.scoreFormat,
            ),
            notes: Value<String>(canonical.notes),
            canonicalStateJson: jsonEncode(canonical.toJson()),
            fieldRevisionsJson: Value<String>(
              existing?.fieldRevisionsJson ?? '{}',
            ),
            createdAtMs: existing?.createdAtMs ?? createdAt,
            updatedAtMs: updatedAt,
            inLibrary: const Value<bool>(true),
            startedYear: Value<int?>(canonical.startedAt?.year),
            startedMonth: Value<int?>(canonical.startedAt?.month),
            startedDay: Value<int?>(canonical.startedAt?.day),
            completedYear: Value<int?>(canonical.completedAt?.year),
            completedMonth: Value<int?>(canonical.completedAt?.month),
            completedDay: Value<int?>(canonical.completedAt?.day),
            tombstonedAtMs: const Value<int?>(null),
          ),
        );

    for (final ProviderUserMediaState snapshot
        in canonical.providerStates.values) {
      await _upsertProviderSnapshotLocked(
        localId: localId,
        accountId: 'active',
        snapshot: snapshot,
        completeSnapshot: true,
      );
    }
    return localId;
  }

  Future<List<LocalMediaFavoriteState>> loadFavorites() =>
      _loadBucket('tracking.favorites', LocalMediaFavoriteState.fromJson);

  Stream<List<LocalMediaFavoriteState>> watchFavorites() =>
      Stream<void>.fromFuture(initialize()).asyncExpand(
        (_) => database
            .trackReadStream(
              (database.select(database.legacyBucketRecords)..where(
                    (table) => table.bucket.equals('tracking.favorites'),
                  ))
                  .watch(),
            )
            .map(
              (rows) => rows.isEmpty
                  ? <LocalMediaFavoriteState>[]
                  : _jsonList(rows.single.valueJson)
                        .whereType<Map>()
                        .map(
                          (value) => LocalMediaFavoriteState.fromJson(
                            Map<String, dynamic>.from(value),
                          ),
                        )
                        .toList(),
            ),
      );

  Stream<List<UserMediaState>> watchTrackingStates() =>
      Stream<void>.fromFuture(initialize()).asyncExpand(
        (_) => database
            .trackReadStream(
              (database.select(
                database.canonicalLibraryRecords,
              )..where((table) => table.inLibrary.equals(true))).watch(),
            )
            .distinct((left, right) {
              if (left.length != right.length) return false;
              for (int index = 0; index < left.length; index++) {
                if (left[index].localId != right[index].localId ||
                    left[index].canonicalStateJson !=
                        right[index].canonicalStateJson) {
                  return false;
                }
              }
              return true;
            })
            .asyncMap(_decodeTrackingRows),
      );

  Future<void> _setFavoriteLocked({
    required String localId,
    required MediaIdentity identity,
    required bool favorite,
    required DateTime at,
    MediaItem? mediaItem,
  }) async {
    final values = await loadFavorites();
    values.removeWhere((value) => value.identity.matches(identity));
    values.add(
      LocalMediaFavoriteState(
        identity: identity,
        favorite: favorite,
        updatedAt: at,
      ),
    );
    await _writeBucketLocked(
      'tracking.favorites',
      values.map((v) => v.toJson()).toList(),
    );
    final row = await (database.select(
      database.canonicalLibraryRecords,
    )..where((table) => table.localId.equals(localId))).getSingleOrNull();
    if (row == null) {
      final shell = UserMediaState(
        identity: identity,
        mediaItem: mediaItem ?? _placeholderMedia(identity),
        status: AniListListStatus.planning,
        progress: 0,
        createdAt: at,
        updatedAt: at,
        source: TrackerSource.anilist,
      );
      await _upsertTrackingStateLocked(shell);
      await (database.update(
        database.canonicalLibraryRecords,
      )..where((table) => table.localId.equals(localId))).write(
        const CanonicalLibraryRecordsCompanion(inLibrary: Value(false)),
      );
    }
    await (database.update(database.canonicalLibraryRecords)
          ..where((table) => table.localId.equals(localId)))
        .write(CanonicalLibraryRecordsCompanion(favorite: Value(favorite)));
  }

  Future<void> saveFavorites(List<LocalMediaFavoriteState> values) async {
    await initialize();
    await database.transaction(() async {
      await _writeBucketLocked(
        'tracking.favorites',
        values.map((LocalMediaFavoriteState value) => value.toJson()).toList(),
      );
      await _applyFavoritesLocked(values, await loadTrackingStates());
    });
  }

  /// Stores the compatibility/local catalog view in the same workspace SQLite
  /// database as the canonical library. This replaces the old multi-megabyte
  /// SharedPreferences payload while TMDB and other non-tracker items keep
  /// their existing behavior.
  Future<List<LibraryItem>> loadLocalLibraryItems() =>
      _loadBucket('local.libraryItems.v2', LibraryItem.fromJson);

  Future<void> saveLocalLibraryItems(List<LibraryItem> values) => _writeBucket(
    'local.libraryItems.v2',
    values.map((LibraryItem value) => value.toJson()).toList(growable: false),
  );

  Future<void> _applyFavoritesLocked(
    List<LocalMediaFavoriteState> favorites,
    List<UserMediaState> states,
  ) async {
    await database
        .update(database.canonicalLibraryRecords)
        .write(
          const CanonicalLibraryRecordsCompanion(favorite: Value<bool>(false)),
        );
    for (final LocalMediaFavoriteState favorite in favorites) {
      if (!favorite.favorite) continue;
      for (final UserMediaState state in states) {
        if (!state.identity.matches(favorite.identity)) continue;
        final String? localId = await _localIdForIdentityLocked(state.identity);
        if (localId == null) break;
        await (database.update(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) => table.localId.equals(localId),
            ))
            .write(
              const CanonicalLibraryRecordsCompanion(
                favorite: Value<bool>(true),
              ),
            );
        break;
      }
    }
  }
}

List<dynamic> _jsonList(String source) {
  try {
    final Object? decoded = jsonDecode(source);
    return decoded is List ? decoded : <dynamic>[];
  } on Object {
    return <dynamic>[];
  }
}
