part of '../canonical_library_repository.dart';

/// Data kept by versions from before the shared library.
extension LibraryLegacyImport on CanonicalLibraryRepository {
  Future<bool> hasMigration(String name) async {
    await initialize();
    final SyncCursorRecord? cursor =
        await (database.select(database.syncCursorRecords)..where(
              (SyncCursorRecords table) =>
                  table.scope.equals('migration:$name'),
            ))
            .getSingleOrNull();
    return cursor?.cursor == 'complete';
  }

  Future<void> markMigrationComplete(String name) async {
    await database
        .into(database.syncCursorRecords)
        .insertOnConflictUpdate(
          SyncCursorRecordsCompanion.insert(
            scope: 'migration:$name',
            cursor: 'complete',
            metadataJson: const Value<String>('{}'),
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
  }

  Future<void> importTrackingData({
    required List<UserMediaState> states,
    required List<SyncJournalEntry> journal,
    required List<LocalMediaFavoriteState> favorites,
    required Map<TrackerSource, TrackerProviderHealth> health,
  }) async {
    await initialize();
    if (await hasMigration('tracking.shared_preferences.v1')) return;
    await database.transaction(() async {
      await _writeBucketLocked(
        'migration.backup.tracking.shared_preferences.v1',
        <String, dynamic>{
          'states': states
              .map((UserMediaState value) => value.toJson())
              .toList(),
          'journal': journal
              .map((SyncJournalEntry value) => value.toJson())
              .toList(),
          'favorites': favorites
              .map((LocalMediaFavoriteState value) => value.toJson())
              .toList(),
          'health': health.values
              .map((TrackerProviderHealth value) => value.toJson())
              .toList(),
        },
      );
      await _saveTrackingStatesLocked(states, tombstoneMissing: false);
      await _writeBucketLocked(
        'tracking.journal',
        journal.map((SyncJournalEntry value) => value.toJson()).toList(),
      );
      await _writeBucketLocked(
        'tracking.favorites',
        favorites
            .map((LocalMediaFavoriteState value) => value.toJson())
            .toList(),
      );
      await _applyFavoritesLocked(favorites, states);
      for (final TrackerProviderHealth value in health.values) {
        await database
            .into(database.providerHealthRecords)
            .insertOnConflictUpdate(
              ProviderHealthRecordsCompanion.insert(
                provider: value.provider.name,
                healthJson: jsonEncode(value.toJson()),
                updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
            );
      }
      int verified = 0;
      for (final UserMediaState state in states) {
        final String? localId = await _localIdForIdentityLocked(state.identity);
        if (localId == null) {
          throw StateError(
            'Canonical Library migration lost ${state.identity.localId}.',
          );
        }
        final CanonicalLibraryRecord? row =
            await (database.select(database.canonicalLibraryRecords)..where(
                  (CanonicalLibraryRecords table) =>
                      table.localId.equals(localId) &
                      table.inLibrary.equals(true),
                ))
                .getSingleOrNull();
        if (row == null) {
          throw StateError(
            'Canonical Library migration did not persist ${state.identity.localId}.',
          );
        }
        verified += 1;
      }
      await database
          .into(database.syncCursorRecords)
          .insertOnConflictUpdate(
            SyncCursorRecordsCompanion.insert(
              scope: 'migration:tracking.shared_preferences.v1',
              cursor: 'complete',
              metadataJson: Value<String>(
                jsonEncode(<String, int>{
                  'states': states.length,
                  'journal': journal.length,
                  'favorites': favorites.length,
                  'verified': verified,
                }),
              ),
              updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
    });
  }

  Future<void> importLegacyLocalLibrary(List<LibraryItem> items) async {
    await initialize();
    const String migration = 'library.localItems.v1';
    if (await hasMigration(migration)) return;
    if (!importsLegacyData) {
      await markMigrationComplete(migration);
      return;
    }
    await database.transaction(() async {
      await _writeBucketLocked(
        'migration.backup.$migration',
        items.map((LibraryItem value) => value.toJson()).toList(),
      );
      final List<UserMediaState> states = await loadTrackingStates();
      final List<LocalMediaFavoriteState> favorites = await loadFavorites();
      for (final LibraryItem item in items) {
        final MediaItem media = item.mediaItem;
        final bool canonical =
            media.type == MediaType.anime ||
            media.externalIds['anilist_type'] == 'MANGA' ||
            media.externalIds.containsKey('anilist') ||
            media.externalIds.containsKey('mal') ||
            media.externalIds.containsKey('shikimori');
        if (!canonical) continue;
        final MediaIdentity incomingIdentity = MediaIdentity.fromExternalIds(
          media.externalIds,
          mediaId: media.id,
        );
        final int existingIndex = states.indexWhere(
          (UserMediaState state) => state.identity.matches(incomingIdentity),
        );
        final int total = media.episodeCount ?? 0;
        final int progress = total > 0
            ? (item.progress.clamp(0.0, 1.0) * total).round()
            : (item.progress >= 1 ? 1 : 0);
        final TrackerSource source = incomingIdentity.anilistId != null
            ? TrackerSource.anilist
            : incomingIdentity.malId != null
            ? TrackerSource.mal
            : TrackerSource.shikimori;
        final UserMediaState migrated = UserMediaState(
          identity: incomingIdentity,
          mediaItem: media,
          status: _canonicalStatus(item.status),
          progress: progress,
          createdAt: item.addedAt.toUtc(),
          updatedAt: item.updatedAt.toUtc(),
          source: source,
        );
        if (existingIndex < 0) {
          states.add(migrated);
        }
        final String localId = await _upsertTrackingStateLocked(
          existingIndex < 0 ? migrated : states[existingIndex],
        );
        final MediaIdentity stableIdentity = MediaIdentity(
          localId: localId,
          kind: incomingIdentity.mediaKind,
          anilistId: incomingIdentity.anilistId,
          malId: incomingIdentity.malId,
          shikimoriId: incomingIdentity.shikimoriId,
        );
        if (item.status == LibraryStatus.favorite &&
            !favorites.any(
              (LocalMediaFavoriteState value) =>
                  value.identity.matches(stableIdentity),
            )) {
          favorites.add(
            LocalMediaFavoriteState(
              identity: stableIdentity,
              favorite: true,
              updatedAt: item.updatedAt.toUtc(),
            ),
          );
        }
        await _appendOperationLocked(
          LibraryOperationDraft(
            localId: localId,
            originKind: LibraryOriginKind.migration,
            intent: LibraryMutationIntent.add,
            fields: <String>{
              'membership',
              'status',
              'progress',
              if (item.status == LibraryStatus.favorite) 'favorite',
            },
            before: const <String, dynamic>{},
            after: <String, dynamic>{'state': migrated.toJson()},
            targets: const <String>{},
            occurredAt: item.updatedAt.toUtc(),
            title: media.title,
          ),
        );
      }
      await _saveTrackingStatesLocked(states, tombstoneMissing: false);
      await _writeBucketLocked(
        'tracking.favorites',
        favorites
            .map((LocalMediaFavoriteState value) => value.toJson())
            .toList(),
      );
      await _applyFavoritesLocked(favorites, states);
      await database
          .into(database.syncCursorRecords)
          .insertOnConflictUpdate(
            SyncCursorRecordsCompanion.insert(
              scope: 'migration:$migration',
              cursor: 'complete',
              metadataJson: Value<String>(
                jsonEncode(<String, dynamic>{'sourceCount': items.length}),
              ),
              updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
    });
  }
}

AniListListStatus _canonicalStatus(LibraryStatus status) => switch (status) {
  LibraryStatus.watching => AniListListStatus.current,
  LibraryStatus.completed => AniListListStatus.completed,
  LibraryStatus.dropped => AniListListStatus.dropped,
  LibraryStatus.planned ||
  LibraryStatus.favorite ||
  LibraryStatus.local => AniListListStatus.planning,
};
