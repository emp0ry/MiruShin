part of '../canonical_library_repository.dart';

/// Joins two records that turned out to be the same title.
extension _LibraryMediaMerge on CanonicalLibraryRepository {
  /// Repairs a legacy provider-only shell after an authenticated snapshot
  /// supplies an exact cross-provider id. Older Shikimori snapshots could be
  /// stored before GraphQL enrichment returned their MAL id, leaving an empty
  /// Shikimori record next to the real MAL/AniList record. The shell is safe to
  /// collapse only when it has no user state, history, playback, or stream
  /// preferences of its own.
  Future<void> _repairExactProviderShellLocked({
    required MediaIdentity identity,
    required TrackerSource source,
  }) async {
    final int? sourceId = identity.idFor(source);
    if (sourceId == null) return;
    final Map<TrackerSource, int?> exactIds = <TrackerSource, int?>{
      TrackerSource.anilist: identity.anilistId,
      TrackerSource.mal: identity.malId,
      TrackerSource.shikimori: identity.shikimoriId,
    };
    if (exactIds.entries.where((entry) => entry.value != null).length < 2) {
      return;
    }

    final ProviderBindingRecord? sourceBinding =
        await (database.select(database.providerBindingRecords)..where(
              (ProviderBindingRecords table) =>
                  table.provider.equals(source.name) &
                  table.mediaKind.equals(identity.mediaKind) &
                  table.externalMediaId.equals(sourceId),
            ))
            .getSingleOrNull();
    if (sourceBinding == null) return;

    final Set<String> exactTargets = <String>{};
    for (final MapEntry<TrackerSource, int?> exact in exactIds.entries) {
      if (exact.key == source || exact.value == null) continue;
      final ProviderBindingRecord? binding =
          await (database.select(database.providerBindingRecords)..where(
                (ProviderBindingRecords table) =>
                    table.provider.equals(exact.key.name) &
                    table.mediaKind.equals(identity.mediaKind) &
                    table.externalMediaId.equals(exact.value!),
              ))
              .getSingleOrNull();
      if (binding != null && binding.localId != sourceBinding.localId) {
        exactTargets.add(binding.localId);
      }
    }
    if (exactTargets.length != 1) return;
    final String targetLocalId = exactTargets.single;
    final String shellLocalId = sourceBinding.localId;

    final CanonicalLibraryRecord? targetLibrary =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(targetLocalId),
            ))
            .getSingleOrNull();
    if (targetLibrary == null) return;
    final CanonicalLibraryRecord? shellLibrary =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(shellLocalId),
            ))
            .getSingleOrNull();

    final LibraryOperationRecord? shellOperation =
        await (database.select(database.libraryOperationRecords)
              ..where(
                (LibraryOperationRecords table) =>
                    table.localId.equals(shellLocalId),
              )
              ..limit(1))
            .getSingleOrNull();
    final EpisodeStateRecord? shellEpisode =
        await (database.select(database.episodeStateRecords)
              ..where(
                (EpisodeStateRecords table) =>
                    table.localId.equals(shellLocalId),
              )
              ..limit(1))
            .getSingleOrNull();
    final StreamPreferenceRecord? shellPreference =
        await (database.select(database.streamPreferenceRecords)
              ..where(
                (StreamPreferenceRecords table) =>
                    table.localId.equals(shellLocalId),
              )
              ..limit(1))
            .getSingleOrNull();
    if (shellLibrary == null &&
        (shellOperation != null ||
            shellEpisode != null ||
            shellPreference != null)) {
      return;
    }

    final List<ProviderBindingRecord> shellBindings =
        await (database.select(database.providerBindingRecords)..where(
              (ProviderBindingRecords table) =>
                  table.localId.equals(shellLocalId),
            ))
            .get();
    if (shellBindings.any(
      (ProviderBindingRecord binding) =>
          binding.provider != source.name ||
          binding.externalMediaId != sourceId,
    )) {
      return;
    }
    final List<ProviderSnapshotRecord> shellSnapshots =
        await (database.select(database.providerSnapshotRecords)..where(
              (ProviderSnapshotRecords table) =>
                  table.localId.equals(shellLocalId),
            ))
            .get();
    if (shellSnapshots.any(
      (ProviderSnapshotRecord snapshot) => snapshot.provider != source.name,
    )) {
      return;
    }

    final ProviderBindingRecord? targetSourceBinding =
        await (database.select(database.providerBindingRecords)..where(
              (ProviderBindingRecords table) =>
                  table.localId.equals(targetLocalId) &
                  table.provider.equals(source.name),
            ))
            .getSingleOrNull();
    if (targetSourceBinding != null &&
        targetSourceBinding.externalMediaId != sourceId) {
      return;
    }

    if (shellLibrary != null) {
      await _mergeVerifiedMediaHistoryLocked(
        targetLibrary,
        shellLibrary,
        source,
      );
    }

    await (database.delete(database.providerSnapshotRecords)..where(
          (ProviderSnapshotRecords table) => table.localId.equals(shellLocalId),
        ))
        .go();
    if (targetSourceBinding == null) {
      await (database.update(database.providerBindingRecords)..where(
            (ProviderBindingRecords table) => table.id.equals(sourceBinding.id),
          ))
          .write(
            ProviderBindingRecordsCompanion(
              localId: Value<String>(targetLocalId),
              evidence: const Value<String>('exact_cross_provider_snapshot'),
              verifiedAtMs: Value<int>(
                DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
              quarantined: const Value<bool>(false),
            ),
          );
    } else {
      await (database.delete(database.providerBindingRecords)..where(
            (ProviderBindingRecords table) => table.id.equals(sourceBinding.id),
          ))
          .go();
    }
    await (database.update(database.mediaAliasRecords)..where(
          (MediaAliasRecords table) => table.localId.equals(shellLocalId),
        ))
        .write(
          MediaAliasRecordsCompanion(localId: Value<String>(targetLocalId)),
        );

    final MediaIdentity exactIdentity = MediaIdentity(
      localId: targetLocalId,
      kind: identity.mediaKind,
      anilistId: identity.anilistId,
      malId: identity.malId,
      shikimoriId: identity.shikimoriId,
    );
    final CanonicalMediaRecord? targetMedia =
        await (database.select(database.canonicalMediaRecords)..where(
              (CanonicalMediaRecords table) =>
                  table.localId.equals(targetLocalId),
            ))
            .getSingleOrNull();
    if (targetMedia != null) {
      final MediaItem media = MediaItem.fromJson(
        _jsonMap(targetMedia.mediaJson),
      );
      await (database.update(database.canonicalMediaRecords)..where(
            (CanonicalMediaRecords table) =>
                table.localId.equals(targetLocalId),
          ))
          .write(
            CanonicalMediaRecordsCompanion(
              mediaJson: Value<String>(
                jsonEncode(
                  media
                      .copyWith(
                        externalIds: exactIdentity.mergeExternalIds(
                          media.externalIds,
                        ),
                      )
                      .toJson(),
                ),
              ),
              updatedAtMs: Value<int>(
                DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
            ),
          );
    }
    final latestTarget = await (database.select(
      database.canonicalLibraryRecords,
    )..where((table) => table.localId.equals(targetLocalId))).getSingle();
    final UserMediaState targetState = UserMediaState.fromJson(
      _jsonMap(latestTarget.canonicalStateJson),
    );
    await (database.update(database.canonicalLibraryRecords)..where(
          (CanonicalLibraryRecords table) =>
              table.localId.equals(targetLocalId),
        ))
        .write(
          CanonicalLibraryRecordsCompanion(
            canonicalStateJson: Value<String>(
              jsonEncode(
                targetState
                    .withIdentity(targetState.identity.merge(exactIdentity))
                    .toJson(),
              ),
            ),
          ),
        );

    final List<LibraryConflictRecord> openIdentityConflicts =
        await (database.select(database.libraryConflictRecords)..where(
              (LibraryConflictRecords table) =>
                  table.fieldName.equals('identity') &
                  table.state.equals('open'),
            ))
            .get();
    final int resolvedAt = DateTime.now().toUtc().millisecondsSinceEpoch;
    for (final LibraryConflictRecord conflict in openIdentityConflicts) {
      final Set<String> conflictMatches = _dynamicStringSet(
        _decodeJsonValue(conflict.localValueJson),
      );
      if (!conflictMatches.contains(targetLocalId) ||
          !conflictMatches.contains(shellLocalId)) {
        continue;
      }
      await (database.update(database.libraryConflictRecords)..where(
            (LibraryConflictRecords table) =>
                table.conflictId.equals(conflict.conflictId),
          ))
          .write(
            LibraryConflictRecordsCompanion(
              state: const Value<String>('resolved'),
              resolvedAtMs: Value<int>(resolvedAt),
            ),
          );
    }
  }

  Future<void> _mergeVerifiedMediaHistoryLocked(
    CanonicalLibraryRecord target,
    CanonicalLibraryRecord duplicate,
    TrackerSource source,
  ) async {
    final root = target.localId;
    final old = duplicate.localId;
    var state = UserMediaState.fromJson(_jsonMap(target.canonicalStateJson));
    final other = UserMediaState.fromJson(
      _jsonMap(duplicate.canonicalStateJson),
    );
    final revisions = _jsonMap(target.fieldRevisionsJson);
    final otherRevisions = _jsonMap(duplicate.fieldRevisionsJson);
    for (final field in providerEntryFields(
      source,
      mediaKind: state.identity.mediaKind,
    )) {
      final left = revisions[field.name];
      final right = otherRevisions[field.name];
      if (_jsonEquivalent(
        providerFieldValue(state, field),
        providerFieldValue(other, field),
      )) {
        revisions[field.name] = _mergeEquivalentRevisions(left, right);
      } else if (_revisionEditTime(right) > _revisionEditTime(left)) {
        state = state.apply(
          _patchFromState(other, {field}),
          state.updatedAt.isAfter(other.updatedAt)
              ? state.updatedAt
              : other.updatedAt,
          providerSource: source,
        );
        revisions[field.name] = right;
      } else if (_revisionEditTime(right) == _revisionEditTime(left)) {
        await _recordProviderReviewLocked(
          localId: root,
          field: field.name,
          source: source,
          accountId:
              (await (database.select(database.providerSnapshotRecords)
                        ..where(
                          (table) =>
                              table.localId.equals(old) &
                              table.provider.equals(source.name),
                        )
                        ..limit(1))
                      .getSingleOrNull())
                  ?.accountId ??
              '',
          current: state,
          incoming: other,
          reason:
              'Verified duplicate has divergent values without an unambiguous newer edit date.',
        );
      }
    }
    for (final item in otherRevisions.entries) {
      if (!revisions.containsKey(item.key)) {
        revisions[item.key] = item.value;
      } else if (item.key == 'membership') {
        revisions[item.key] = _mergeEquivalentRevisions(
          revisions[item.key],
          item.value,
        );
      } else if (item.key.startsWith('episodeProgress:') &&
          _revisionEditTime(item.value) >
              _revisionEditTime(revisions[item.key])) {
        revisions[item.key] = item.value;
      }
    }
    // Move audit records intact; revisions continue referring to their original IDs.
    await (database.update(database.libraryOperationRecords)
          ..where((t) => t.localId.equals(old)))
        .write(LibraryOperationRecordsCompanion(localId: Value(root)));
    await (database.update(database.libraryConflictRecords)
          ..where((t) => t.localId.equals(old)))
        .write(LibraryConflictRecordsCompanion(localId: Value(root)));
    final episodes = await (database.select(
      database.episodeStateRecords,
    )..where((t) => t.localId.equals(old))).get();
    for (final episode in episodes) {
      final existing =
          await (database.select(database.episodeStateRecords)..where(
                (t) =>
                    t.localId.equals(root) &
                    t.seasonNumber.equals(episode.seasonNumber) &
                    t.episodeNumber.equals(episode.episodeNumber) &
                    t.watchCycle.equals(episode.watchCycle),
              ))
              .getSingleOrNull();
      if (existing == null) {
        await (database.update(
          database.episodeStateRecords,
        )..where((t) => t.episodeStateId.equals(episode.episodeStateId))).write(
          EpisodeStateRecordsCompanion(
            localId: Value(root),
            episodeStateId: Value(
              '$root:${episode.watchCycle}:${episode.seasonNumber}:${episode.episodeNumber}',
            ),
          ),
        );
      } else {
        if (episode.updatedAtMs > existing.updatedAtMs) {
          await (database.update(
                database.episodeStateRecords,
              )..where((t) => t.episodeStateId.equals(existing.episodeStateId)))
              .write(
                EpisodeStateRecordsCompanion(
                  positionSeconds: Value(episode.positionSeconds),
                  durationSeconds: Value(episode.durationSeconds),
                  completed: Value(episode.completed || existing.completed),
                  updatedAtMs: Value(episode.updatedAtMs),
                ),
              );
        }
        await (database.delete(
          database.episodeStateRecords,
        )..where((t) => t.episodeStateId.equals(episode.episodeStateId))).go();
      }
    }
    await (database.update(database.streamPreferenceRecords)
          ..where((t) => t.localId.equals(old)))
        .write(StreamPreferenceRecordsCompanion(localId: Value(root)));
    final snapshots = await (database.select(
      database.providerSnapshotRecords,
    )..where((t) => t.localId.equals(old))).get();
    for (final snapshot in snapshots) {
      final existing =
          await (database.select(database.providerSnapshotRecords)..where(
                (t) =>
                    t.localId.equals(root) &
                    t.provider.equals(snapshot.provider) &
                    t.accountId.equals(snapshot.accountId),
              ))
              .getSingleOrNull();
      final remote = _providerStateFromSnapshot(snapshot);
      if (remote != null &&
          (existing == null || snapshot.fetchedAtMs > existing.fetchedAtMs)) {
        await _writeFullProviderSnapshotLocked(
          localId: root,
          source: TrackerSource.fromName(snapshot.provider),
          accountId: snapshot.accountId,
          state: remote.withIdentity(remote.identity.withLocalId(root)),
          destructiveConfirmationCount: snapshot.destructiveConfirmationCount,
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(
            snapshot.fetchedAtMs,
            isUtc: true,
          ),
        );
      }
    }
    // Keep the old media row as an alias anchor for older references.
    await database
        .into(database.mediaAliasRecords)
        .insertOnConflictUpdate(
          MediaAliasRecordsCompanion.insert(
            alias: old,
            localId: root,
            createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
    final journal = await loadJournal();
    await _writeBucketLocked('tracking.journal', [
      for (final job in journal)
        (job.identity.localId == old
                ? job.withIdentity(job.identity.withLocalId(root))
                : job)
            .toJson(),
    ]);
    final favorites = await loadFavorites();
    final byIdentity = <String, LocalMediaFavoriteState>{};
    for (var favorite in favorites) {
      if (favorite.identity.localId == old) {
        favorite = favorite.withIdentity(favorite.identity.withLocalId(root));
      }
      final key = favorite.identity.localId;
      if (byIdentity[key] == null ||
          favorite.updatedAt.isAfter(byIdentity[key]!.updatedAt)) {
        byIdentity[key] = favorite;
      }
    }
    await _writeBucketLocked(
      'tracking.favorites',
      byIdentity.values.map((f) => f.toJson()).toList(),
    );
    await (database.update(
      database.canonicalLibraryRecords,
    )..where((t) => t.localId.equals(root))).write(
      CanonicalLibraryRecordsCompanion(
        canonicalStateJson: Value(jsonEncode(state.toJson())),
        fieldRevisionsJson: Value(jsonEncode(revisions)),
        watchCycle: Value(
          target.watchCycle > duplicate.watchCycle
              ? target.watchCycle
              : duplicate.watchCycle,
        ),
        favorite: Value(byIdentity[root]?.favorite ?? target.favorite),
      ),
    );
    await (database.delete(
      database.canonicalLibraryRecords,
    )..where((t) => t.localId.equals(old))).go();
  }
}

Object? _mergeEquivalentRevisions(Object? current, Object? incoming) {
  final values = <Object?>[];
  for (final value in [
    ..._revisionLeaves(current),
    ..._revisionLeaves(incoming),
  ]) {
    if (value != null && !values.any((v) => _jsonEquivalent(v, value))) {
      values.add(value);
    }
  }
  return values.length == 1 ? values.single : values;
}
