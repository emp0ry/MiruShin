part of 'canonical_library_repository.dart';

class LibraryImportPreview {
  LibraryImportPreview._(
    this.workspaceId,
    this.entries,
    this.existing,
    this.conflicts,
  );

  final String workspaceId;
  final List<UserMediaState> entries;
  final int existing;
  final int conflicts;
}

extension LibraryFileImport on CanonicalLibraryRepository {
  Future<LibraryImportPreview> previewLibraryImport(
    List<UserMediaState> entries,
  ) async {
    await initialize();
    return database.transaction(() => _previewImportLocked(entries));
  }

  // Resolve the same provider bindings and aliases as _resolveOrCreateMediaLocked.
  // Never merge by title or assume that MAL and Shikimori share an ID.
  Future<LibraryImportPreview> _previewImportLocked(
    List<UserMediaState> entries,
  ) async {
    final table = database.canonicalLibraryRecords;
    final active =
        await (database.selectOnly(table)
              ..addColumns([table.localId])
              ..where(table.inLibrary.equals(true)))
            .map((row) => row.read(table.localId)!)
            .get();
    final occupied = active.toSet();
    final aliases = {
      for (final row in await database.select(database.mediaAliasRecords).get())
        row.alias: row.localId,
    };
    final bindings = await database
        .select(database.providerBindingRecords)
        .get();
    final byExternal = {
      for (final row in bindings)
        (row.mediaKind, row.provider, row.externalMediaId): row,
    };
    final byLocal = {
      for (final row in bindings) (row.localId, row.provider): row,
    };
    final additions = <UserMediaState>[];
    var existing = 0;
    var conflicts = 0;
    final seen = <(String, TrackerSource, int)>{};
    for (final state in entries) {
      final identity = state.identity;
      final kind = identity.mediaKind;
      final keys = [
        for (final provider in TrackerSource.values)
          if (identity.idFor(provider) case final int id) (kind, provider, id),
      ];
      final matches = <String>{
        ?aliases[identity.localId],
        ?aliases[state.mediaItem.id],
      };
      var conflict = keys.isEmpty;
      for (final (_, provider, id) in keys) {
        final binding = byExternal[(kind, provider.name, id)];
        if (binding == null) continue;
        matches.add(binding.localId);
        if (binding.quarantined) conflict = true;
      }
      final localId = matches.firstOrNull;
      for (final (_, provider, id) in keys) {
        final other = byLocal[(localId, provider.name)];
        if (other != null &&
            (other.externalMediaId != id || other.mediaKind != kind)) {
          conflict = true;
        }
      }
      if (matches.length > 1 || conflict) {
        conflicts++;
      } else if (keys.any(seen.contains) ||
          (localId != null && !occupied.add(localId))) {
        existing++;
      } else {
        seen.addAll(keys);
        additions.add(state);
      }
    }
    return LibraryImportPreview._(
      workspaceId,
      List.unmodifiable(additions),
      existing,
      conflicts,
    );
  }

  /// Commit only the rows confirmed in the preview. An intervening sync or
  /// second import may remove candidates, never add unseen ones or overwrite edits.
  Future<int> addLibraryImport(LibraryImportPreview preview) async {
    if (preview.workspaceId != workspaceId) throw StateError('Library changed');
    await initialize();
    return database.transaction(() async {
      final pending = await _previewImportLocked(preview.entries);
      if (pending.entries.isEmpty) return 0;
      final ids = (await _readBucketLocked(
        'tracking.stateIds',
      )).whereType<String>().toSet();
      for (final incoming in pending.entries) {
        final localId = await _upsertTrackingStateLocked(incoming);
        final stored = incoming.withIdentity(
          incoming.identity.withLocalId(localId),
        );
        ids.add(localId);
        await _appendOperationLocked(
          LibraryOperationDraft(
            localId: localId,
            originKind: LibraryOriginKind.user,
            intent: LibraryMutationIntent.add,
            fields: {
              'membership',
              'status',
              'progress',
              if (stored.identity.mediaKind == 'manga') 'progressVolumes',
              if (stored.score != null) 'score',
              if (stored.notes.isNotEmpty) 'notes',
              if (stored.repeat > 0) 'repeat',
              if (stored.startedAt != null) 'startedAt',
              if (stored.completedAt != null) 'completedAt',
            },
            before: const {},
            after: {'state': stored.toJson()},
            targets: const {'drive'},
            occurredAt: stored.updatedAt,
            title: stored.mediaItem.title,
          ),
        );
      }
      await _saveTrackingMembershipLocked(ids, tombstoneMissing: false);
      return pending.entries.length;
    });
  }
}
