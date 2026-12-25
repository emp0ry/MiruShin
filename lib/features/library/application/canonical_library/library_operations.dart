part of '../canonical_library_repository.dart';

/// Changes made by the user and the log of operations behind them.
extension LibraryOperations on CanonicalLibraryRepository {
  Future<void> commitTrackingMutation({
    String? operationId,
    required List<UserMediaState> states,
    required List<SyncJournalEntry> journal,
    required List<LocalMediaFavoriteState> favorites,
    required MediaIdentity identity,
    required UserMediaPatch patch,
    required Set<TrackerSource> targets,
    required DateTime occurredAt,
    String? mediaTitle,
    LibraryOriginKind originKind = LibraryOriginKind.user,
    String? originId,
    TrackingEpisodeCheckpoint? episodeCheckpoint,
  }) async {
    await initialize();
    await database.transaction(() async {
      final String? knownId = await _localIdForIdentityLocked(identity);
      final CanonicalLibraryRecord? liveRow = knownId == null
          ? null
          : await (database.select(database.canonicalLibraryRecords)
                  ..where((table) => table.localId.equals(knownId)))
                .getSingleOrNull();
      final UserMediaState? before = liveRow?.inLibrary == true
          ? UserMediaState.fromJson(_jsonMap(liveRow!.canonicalStateJson))
          : null;
      UserMediaState? after;
      for (final UserMediaState state in states) {
        if (state.identity.matches(identity)) {
          after = state;
          break;
        }
      }
      // The caller's list was read before this transaction. Apply only the
      // requested fields to the live row, never replace a workspace with that
      // stale list (background reconciliation can run meanwhile).
      if (patch.delete) {
        after = null;
      } else if (before != null) {
        UserMediaState live = before.withIdentity(
          before.identity.merge(identity),
        );
        if ((live.mediaItem.episodeCount ?? 0) <= 0 &&
            (after?.mediaItem.episodeCount ?? 0) > 0) {
          live = live.withMediaItem(
            live.mediaItem.copyWith(
              episodeCount: after!.mediaItem.episodeCount,
            ),
          );
        }
        after = live.apply(patch, occurredAt);
      } else if (!patch.touchesLibraryState) {
        // A stale caller can still hold this row after a concurrent deletion.
        // Favorite/checkpoint-only actions must never re-add membership.
        after = null;
      }
      final String localId = await _resolveOrCreateMediaLocked(
        identity: after?.identity ?? before?.identity ?? identity,
        mediaItem:
            after?.mediaItem ??
            before?.mediaItem ??
            _placeholderMedia(identity),
      );
      MediaIdentity canonicalIdentity(MediaIdentity value) => MediaIdentity(
        localId: localId,
        kind: value.mediaKind,
        anilistId: value.anilistId,
        malId: value.malId,
        shikimoriId: value.shikimoriId,
      );
      final UserMediaState? canonicalBefore = before?.withIdentity(
        canonicalIdentity(before.identity),
      );
      UserMediaState? canonicalAfter = after?.withIdentity(
        canonicalIdentity(after.identity),
      );
      final effectiveFields = canonicalBefore == null
          ? patch.fields
          : patch.fields.where((field) {
              if (field == UserMediaField.favorite) {
                return (liveRow?.favorite ?? false) != patch.favorite;
              }
              return !_jsonEquivalent(
                _canonicalFieldValue(
                  field.name,
                  canonicalBefore,
                  membership: true,
                  favorite: liveRow?.favorite ?? false,
                ),
                _canonicalFieldValue(
                  field.name,
                  canonicalAfter,
                  membership: true,
                  favorite: liveRow?.favorite ?? false,
                ),
              );
            }).toSet();
      if (effectiveFields.isEmpty &&
          canonicalBefore != null &&
          canonicalAfter != null) {
        canonicalAfter = canonicalAfter.apply(
          UserMediaPatch(fields: {}),
          canonicalBefore.updatedAt,
        );
      }
      if (canonicalAfter != null) {
        await _upsertTrackingStateLocked(canonicalAfter);
      } else if (before != null && patch.delete) {
        await (database.update(
          database.canonicalLibraryRecords,
        )..where((table) => table.localId.equals(localId))).write(
          CanonicalLibraryRecordsCompanion(
            inLibrary: const Value(false),
            tombstonedAtMs: Value(occurredAt.toUtc().millisecondsSinceEpoch),
            updatedAtMs: Value(occurredAt.toUtc().millisecondsSinceEpoch),
          ),
        );
      }
      final Set<String> activeIds = (await _readBucketLocked(
        'tracking.stateIds',
      )).whereType<String>().toSet();
      if (canonicalAfter != null) activeIds.add(localId);
      if (patch.delete) activeIds.remove(localId);
      await _writeBucketLocked('tracking.stateIds', activeIds.toList()..sort());
      final List<SyncJournalEntry> liveJournal = await loadJournal();
      for (final SyncJournalEntry entry in journal) {
        if (entry.operationId == operationId &&
            !liveJournal.any(
              (value) => value.operationId == entry.operationId,
            )) {
          if (effectiveFields.isNotEmpty ||
              patch.delete ||
              (canonicalBefore == null && canonicalAfter != null)) {
            liveJournal.add(
              SyncJournalEntry.fromJson({
                ...entry.toJson(),
                'patch': _patchSubset(entry.patch, effectiveFields).toJson(),
              }),
            );
          }
        }
      }
      await _writeBucketLocked(
        'tracking.journal',
        liveJournal.map((value) => value.toJson()).toList(),
      );
      final bool beforeFavorite = liveRow?.favorite ?? false;
      final bool afterFavorite = patch.touches(UserMediaField.favorite)
          ? patch.favorite ?? beforeFavorite
          : beforeFavorite;
      if (patch.touches(UserMediaField.favorite)) {
        await _setFavoriteLocked(
          localId: localId,
          identity: canonicalIdentity(
            after?.identity ?? before?.identity ?? identity,
          ),
          favorite: afterFavorite,
          at: occurredAt,
          mediaItem: after?.mediaItem ?? before?.mediaItem,
        );
      }
      final bool addsMembership =
          canonicalBefore == null && canonicalAfter != null;
      EpisodeStateRecord? previousEpisode;
      if (episodeCheckpoint != null) {
        final String episodeId =
            '$localId:${episodeCheckpoint.watchCycle}:${episodeCheckpoint.season}:${episodeCheckpoint.episode}';
        previousEpisode =
            await (database.select(database.episodeStateRecords)..where(
                  (EpisodeStateRecords table) =>
                      table.episodeStateId.equals(episodeId),
                ))
                .getSingleOrNull();
        await database
            .into(database.episodeStateRecords)
            .insertOnConflictUpdate(
              EpisodeStateRecordsCompanion.insert(
                episodeStateId: episodeId,
                localId: localId,
                seasonNumber: episodeCheckpoint.season,
                episodeNumber: episodeCheckpoint.episode,
                positionSeconds: Value<int>(
                  episodeCheckpoint.positionSeconds.clamp(0, 0x7fffffff),
                ),
                durationSeconds: Value<int?>(episodeCheckpoint.durationSeconds),
                completed: Value<bool>(episodeCheckpoint.completed),
                watchCycle: Value<int>(episodeCheckpoint.watchCycle),
                updatedAtMs: occurredAt.toUtc().millisecondsSinceEpoch,
              ),
            );
      }
      // An episode opened again keeps its watched mark. Only its position
      // tells that it has been watched once more.
      final bool completedEpisodeNow =
          episodeCheckpoint?.completed == true &&
          (previousEpisode == null ||
              !previousEpisode.completed ||
              (previousEpisode.positionSeconds > 0 &&
                  previousEpisode.positionSeconds <
                      (previousEpisode.durationSeconds ?? 0) * 0.85));
      if (effectiveFields.isEmpty &&
          !addsMembership &&
          !patch.delete &&
          episodeCheckpoint == null) {
        return;
      }
      await _appendOperationLocked(
        LibraryOperationDraft(
          operationId: operationId,
          localId: localId,
          originKind: originKind,
          originId: originId,
          intent: completedEpisodeNow
              ? LibraryMutationIntent.episodeCompleted
              : addsMembership
              ? LibraryMutationIntent.add
              : patch.delete
              ? LibraryMutationIntent.remove
              : patch.touches(UserMediaField.progress)
              ? LibraryMutationIntent.progress
              : LibraryMutationIntent.edit,
          fields: <String>{
            ...effectiveFields.map((UserMediaField field) => field.name),
            if (episodeCheckpoint != null) 'episodeProgress',
            if (addsMembership) 'membership',
            if (patch.delete) 'membership',
          },
          before: <String, dynamic>{
            if (canonicalBefore != null) 'state': canonicalBefore.toJson(),
            if (patch.touches(UserMediaField.favorite))
              'favorite': beforeFavorite,
            if (previousEpisode != null)
              'episode': <String, dynamic>{
                'season': previousEpisode.seasonNumber,
                'episode': previousEpisode.episodeNumber,
                'positionSeconds': previousEpisode.positionSeconds,
                'durationSeconds': previousEpisode.durationSeconds,
                'completed': previousEpisode.completed,
                'watchCycle': previousEpisode.watchCycle,
              },
          },
          after: <String, dynamic>{
            if (canonicalAfter != null) 'state': canonicalAfter.toJson(),
            if (patch.touches(UserMediaField.favorite))
              'favorite': afterFavorite,
            if (episodeCheckpoint != null)
              'episode': <String, dynamic>{
                'season': episodeCheckpoint.season,
                'episode': episodeCheckpoint.episode,
                'positionSeconds': episodeCheckpoint.positionSeconds,
                'durationSeconds': episodeCheckpoint.durationSeconds,
                'completed': episodeCheckpoint.completed,
                'watchCycle': episodeCheckpoint.watchCycle,
              },
          },
          targets:
              (effectiveFields.isEmpty && !addsMembership && !patch.delete
                      ? <TrackerSource>{}
                      : targets)
                  .map((TrackerSource source) => source.name)
                  .toSet(),
          occurredAt: occurredAt,
          title:
              mediaTitle ?? after?.mediaItem.title ?? before?.mediaItem.title,
          targetAccountIds: <String, String>{
            for (final SyncJournalEntry entry in journal)
              if (entry.operationId == operationId)
                for (final MapEntry<TrackerSource, String> account
                    in entry.targetAccountIds.entries)
                  account.key.name: account.value,
          },
        ),
      );
    });
  }

  Future<String> appendOperation(LibraryOperationDraft draft) async {
    await initialize();
    return database.transaction(() => _appendOperationLocked(draft));
  }

  Future<void> _writeReceivedEpisodeCheckpointLocked(
    String localId,
    Map<String, dynamic> checkpoint,
    DateTime at,
    EpisodeStateRecord? previous,
  ) async {
    final season = (checkpoint['season'] as num?)?.toInt() ?? 1;
    final episode = (checkpoint['episode'] as num?)?.toDouble() ?? 1;
    final cycle = (checkpoint['watchCycle'] as num?)?.toInt() ?? 0;
    await database
        .into(database.episodeStateRecords)
        .insertOnConflictUpdate(
          EpisodeStateRecordsCompanion.insert(
            episodeStateId: '$localId:$cycle:$season:$episode',
            localId: localId,
            seasonNumber: season,
            episodeNumber: episode,
            watchCycle: Value(cycle),
            positionSeconds: Value(
              ((checkpoint['positionSeconds'] as num?)?.toInt() ?? 0).clamp(
                0,
                0x7fffffff,
              ),
            ),
            durationSeconds: Value(
              (checkpoint['durationSeconds'] as num?)?.toInt() ??
                  previous?.durationSeconds,
            ),
            completed: Value(checkpoint['completed'] == true),
            updatedAtMs: at.toUtc().millisecondsSinceEpoch,
          ),
        );
  }

  Future<String> _appendOperationLocked(LibraryOperationDraft draft) async {
    final String operationId = draft.operationId ?? _uuid.v7();
    final String currentDeviceId = await deviceId();
    final Set<String> deliveryTargets = <String>{...draft.targets};
    CanonicalLibraryRecord? entry =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(draft.localId),
            ))
            .getSingleOrNull();
    if (entry == null &&
        (draft.fields.contains('episodeProgress') ||
            draft.fields.contains('streamPreference'))) {
      final media = await (database.select(
        database.canonicalMediaRecords,
      )..where((table) => table.localId.equals(draft.localId))).getSingle();
      entry = await _ensureHiddenTrackingRowLocked(
        draft.localId,
        MediaItem.fromJson(_jsonMap(media.mediaJson)),
        draft.occurredAt,
      );
    }
    final Map<String, dynamic> revisions = _jsonMap(entry?.fieldRevisionsJson);
    final Map<String, dynamic> beforeRevisions = Map<String, dynamic>.from(
      revisions,
    );
    final episodeKey = draft.fields.contains('episodeProgress')
        ? _episodeRevisionKey(draft.after['episode'])
        : null;
    if (episodeKey != null) {
      // The next checkpoint depends on this episode, not the most recently
      // touched episode elsewhere in the same title.
      beforeRevisions['episodeProgress'] = revisions[episodeKey];
    }
    for (final MapEntry<String, List<Object?>> alternate
        in draft.baseRevisionAlternatives.entries) {
      if (!draft.fields.contains(alternate.key)) continue;
      final List<Object?> acceptedBases = <Object?>[
        beforeRevisions[alternate.key],
      ];
      for (final Object? revision in alternate.value) {
        if (!acceptedBases.any(
          (Object? existing) => _jsonEquivalent(existing, revision),
        )) {
          acceptedBases.add(revision);
        }
      }
      beforeRevisions[alternate.key] = acceptedBases;
    }
    for (final String field in draft.fields) {
      revisions[field] = <String, dynamic>{
        'counter': _revisionCounter(beforeRevisions[field]) + 1,
        'deviceId': currentDeviceId,
        'operationId': operationId,
        'origin': draft.originKind.name,
        'occurredAtMs': draft.occurredAt.toUtc().millisecondsSinceEpoch,
        'editTimeVerified':
            draft.originKind != LibraryOriginKind.provider ||
            draft.editTimeVerified,
      };
    }
    if (episodeKey != null) {
      revisions[episodeKey] = revisions['episodeProgress'];
    }
    if (entry != null) {
      await (database.update(database.canonicalLibraryRecords)..where(
            (CanonicalLibraryRecords table) =>
                table.localId.equals(draft.localId),
          ))
          .write(
            CanonicalLibraryRecordsCompanion(
              fieldRevisionsJson: Value<String>(jsonEncode(revisions)),
            ),
          );
    }
    await database
        .into(database.libraryOperationRecords)
        .insert(
          LibraryOperationRecordsCompanion.insert(
            operationId: operationId,
            localId: draft.localId,
            deviceId: currentDeviceId,
            originKind: draft.originKind.name,
            originId: Value<String?>(draft.originId),
            intent: draft.intent.name,
            fieldsJson: jsonEncode(draft.fields.toList()..sort()),
            beforeJson: jsonEncode(draft.before),
            afterJson: jsonEncode(draft.after),
            baseRevisionsJson: jsonEncode(beforeRevisions),
            resultingRevisionsJson: jsonEncode(revisions),
            targetsJson: jsonEncode(deliveryTargets.toList()..sort()),
            undoOf: Value<String?>(draft.undoOf),
            title: Value<String?>(draft.title),
            visibleInLog: Value<bool>(draft.visibleInLog),
            occurredAtMs: draft.occurredAt.toUtc().millisecondsSinceEpoch,
          ),
        );
    for (final String target in deliveryTargets) {
      await database
          .into(database.outboxDeliveryRecords)
          .insertOnConflictUpdate(
            OutboxDeliveryRecordsCompanion.insert(
              deliveryId: '$operationId:$target',
              operationId: operationId,
              target: target,
              state: 'pending',
              accountId: Value<String?>(draft.targetAccountIds[target]),
            ),
          );
    }
    return operationId;
  }

  Future<CanonicalLibraryRecord> _ensureHiddenTrackingRowLocked(
    String localId,
    MediaItem media,
    DateTime at,
  ) async {
    final known = MediaIdentity.fromExternalIds(
      media.externalIds,
      mediaId: media.id,
    );
    await _upsertTrackingStateLocked(
      UserMediaState(
        identity: MediaIdentity(
          localId: localId,
          kind: known.mediaKind,
          anilistId: known.anilistId,
          malId: known.malId,
          shikimoriId: known.shikimoriId,
        ),
        mediaItem: media,
        status: AniListListStatus.planning,
        progress: 0,
        createdAt: at,
        updatedAt: at,
        source: TrackerSource.anilist,
      ),
    );
    await (database.update(database.canonicalLibraryRecords)
          ..where((table) => table.localId.equals(localId)))
        .write(const CanonicalLibraryRecordsCompanion(inLibrary: Value(false)));
    return (database.select(
      database.canonicalLibraryRecords,
    )..where((table) => table.localId.equals(localId))).getSingle();
  }

  Future<void> _refreshActiveIdsLocked() async {
    final table = database.canonicalLibraryRecords;
    final rows =
        await (database.selectOnly(table)
              ..addColumns([table.localId])
              ..where(table.inLibrary.equals(true)))
            .get();
    await _writeBucketLocked(
      'tracking.stateIds',
      rows.map((row) => row.read(table.localId)!).toList()..sort(),
    );
  }

  Future<Map<String, Map<String, dynamic>>> _readRevisionGraphLocked() async {
    final table = database.libraryOperationRecords;
    // Causal checks need small revision edges, not every title's rich media
    // payload repeated throughout the entire operation history.
    final rows =
        await (database.selectOnly(table)..addColumns([
              table.operationId,
              table.baseRevisionsJson,
              table.originKind,
              table.fieldsJson,
            ]))
            .get();
    final result = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final bases = _jsonMap(row.read(table.baseRevisionsJson));
      result[row.read(table.operationId)!] = {
        'originKind': row.read(table.originKind),
        'baseRevisions': {
          for (final field in _jsonStringSet(row.read(table.fieldsJson)!))
            field: bases[field],
        },
      };
    }
    return result;
  }
}

int _revisionCounter(Object? value) =>
    _revisionLeaves(value).fold(0, (count, revision) {
      final next = (_jsonMap(revision)['counter'] as num?)?.toInt() ?? 0;
      return count > next ? count : next;
    });
