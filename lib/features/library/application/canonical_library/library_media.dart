part of '../canonical_library_repository.dart';

/// Titles, their provider ids and what is shown about them.
extension LibraryMedia on CanonicalLibraryRepository {
  Future<String> resolveOrCreateMedia({
    required MediaIdentity identity,
    required MediaItem mediaItem,
  }) async {
    await initialize();
    return database.transaction(
      () =>
          _resolveOrCreateMediaLocked(identity: identity, mediaItem: mediaItem),
    );
  }

  /// Merges richer presentation data without changing the user's tracking
  /// state. The library row keeps its own copy, so a title remains fully
  /// renderable while providers are unavailable.
  Future<MediaItem> enrichPresentationMetadata({
    required MediaIdentity identity,
    required MediaItem mediaItem,
  }) async {
    await initialize();
    return database.transaction(() async {
      final String localId = await _resolveOrCreateMediaLocked(
        identity: identity,
        mediaItem: mediaItem,
      );
      return _refreshLibraryPresentationLocked(localId);
    });
  }

  Future<MediaItem> _refreshLibraryPresentationLocked(String localId) async {
    final CanonicalMediaRecord storedMedia =
        await (database.select(database.canonicalMediaRecords)..where(
              (CanonicalMediaRecords table) => table.localId.equals(localId),
            ))
            .getSingle();
    final MediaItem merged = MediaItem.fromJson(
      _jsonMap(storedMedia.mediaJson),
    );
    final CanonicalLibraryRecord? libraryRow =
        await (database.select(database.canonicalLibraryRecords)..where(
              (CanonicalLibraryRecords table) =>
                  table.localId.equals(localId) & table.inLibrary.equals(true),
            ))
            .getSingleOrNull();
    if (libraryRow == null) return merged;

    final UserMediaState before = UserMediaState.fromJson(
      _jsonMap(libraryRow.canonicalStateJson),
    );
    final UserMediaState after = before.withMediaItem(merged);
    if (libraryRow.canonicalStateJson == jsonEncode(after.toJson())) {
      return merged;
    }
    await (database.update(database.canonicalLibraryRecords)..where(
          (CanonicalLibraryRecords table) => table.localId.equals(localId),
        ))
        .write(
          CanonicalLibraryRecordsCompanion(
            canonicalStateJson: Value<String>(jsonEncode(after.toJson())),
          ),
        );
    return merged;
  }

  /// Persists an exact provider id learned after a local entry was created.
  ///
  /// Identity discovery is deliberately separate from user-state mutations:
  /// learning an id must not change status, progress, timestamps, membership,
  /// or create a visible Library Log event. Conflicting bindings are recorded
  /// by the normal quarantine path and rejected.
  Future<bool> attachVerifiedProviderBinding({
    required MediaIdentity identity,
    required TrackerSource provider,
    required int externalMediaId,
    required String evidence,
  }) async {
    if (externalMediaId <= 0) return false;
    await initialize();
    return database.transaction(() async {
      final String? localId = await _localIdForIdentityLocked(identity);
      if (localId == null) return false;
      final bool attached = await _upsertBindingLocked(
        localId: localId,
        provider: provider.name,
        mediaKind: identity.mediaKind,
        externalMediaId: externalMediaId,
        evidence: evidence,
      );
      if (!attached) return false;

      final MediaIdentity nextIdentity = MediaIdentity(
        localId: localId,
        kind: identity.mediaKind,
        anilistId: provider == TrackerSource.anilist
            ? externalMediaId
            : identity.anilistId,
        malId: provider == TrackerSource.mal ? externalMediaId : identity.malId,
        shikimoriId: provider == TrackerSource.shikimori
            ? externalMediaId
            : identity.shikimoriId,
      );

      final CanonicalMediaRecord? mediaRow =
          await (database.select(database.canonicalMediaRecords)..where(
                (CanonicalMediaRecords table) => table.localId.equals(localId),
              ))
              .getSingleOrNull();
      if (mediaRow != null) {
        try {
          final Object? decoded = jsonDecode(mediaRow.mediaJson);
          if (decoded is Map) {
            final MediaItem media = MediaItem.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            final MediaItem nextMedia = media.copyWith(
              externalIds: nextIdentity.mergeExternalIds(media.externalIds),
            );
            await (database.update(database.canonicalMediaRecords)..where(
                  (CanonicalMediaRecords table) =>
                      table.localId.equals(localId),
                ))
                .write(
                  CanonicalMediaRecordsCompanion(
                    mediaJson: Value<String>(jsonEncode(nextMedia.toJson())),
                    updatedAtMs: Value<int>(
                      DateTime.now().toUtc().millisecondsSinceEpoch,
                    ),
                  ),
                );
          }
        } on Object {
          // The verified binding remains useful even if cached presentation
          // metadata is corrupt and has to be repaired separately.
        }
      }

      final CanonicalLibraryRecord? libraryRow =
          await (database.select(database.canonicalLibraryRecords)..where(
                (CanonicalLibraryRecords table) =>
                    table.localId.equals(localId),
              ))
              .getSingleOrNull();
      if (libraryRow != null) {
        try {
          final Object? decoded = jsonDecode(libraryRow.canonicalStateJson);
          if (decoded is Map) {
            final UserMediaState state = UserMediaState.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            await (database.update(database.canonicalLibraryRecords)..where(
                  (CanonicalLibraryRecords table) =>
                      table.localId.equals(localId),
                ))
                .write(
                  CanonicalLibraryRecordsCompanion(
                    canonicalStateJson: Value<String>(
                      jsonEncode(state.withIdentity(nextIdentity).toJson()),
                    ),
                  ),
                );
          }
        } on Object {
          // Keep the exact binding. Corrupt canonical state is isolated by the
          // normal Library loader and must not turn into a wrong provider id.
        }
      }

      final String providerAlias = identity.mediaKind == 'manga'
          ? '${provider.name}:manga:$externalMediaId'
          : '${provider.name}:$externalMediaId';
      await database
          .into(database.mediaAliasRecords)
          .insertOnConflictUpdate(
            MediaAliasRecordsCompanion.insert(
              alias: providerAlias,
              localId: localId,
              createdAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            ),
          );
      return true;
    });
  }

  Future<String> _resolveOrCreateMediaLocked({
    required MediaIdentity identity,
    required MediaItem mediaItem,
  }) async {
    final Set<String> matches = <String>{};
    if (identity.localId.trim().isNotEmpty) {
      final MediaAliasRecord? alias =
          await (database.select(database.mediaAliasRecords)..where(
                (MediaAliasRecords table) =>
                    table.alias.equals(identity.localId),
              ))
              .getSingleOrNull();
      if (alias != null) matches.add(alias.localId);

      final CanonicalMediaRecord? direct =
          await (database.select(database.canonicalMediaRecords)..where(
                (CanonicalMediaRecords table) =>
                    table.localId.equals(identity.localId),
              ))
              .getSingleOrNull();
      if (direct != null && alias == null) matches.add(direct.localId);
    }
    if (mediaItem.id.trim().isNotEmpty) {
      final MediaAliasRecord? mediaAlias =
          await (database.select(database.mediaAliasRecords)..where(
                (MediaAliasRecords table) => table.alias.equals(mediaItem.id),
              ))
              .getSingleOrNull();
      if (mediaAlias != null) matches.add(mediaAlias.localId);
    }

    final Map<String, int?> ids = <String, int?>{
      TrackerSource.anilist.name: identity.anilistId,
      TrackerSource.mal.name: identity.malId,
      TrackerSource.shikimori.name: identity.shikimoriId,
    };
    for (final MapEntry<String, int?> id in ids.entries) {
      if (id.value == null || id.value! <= 0) continue;
      final ProviderBindingRecord? binding =
          await (database.select(database.providerBindingRecords)..where(
                (ProviderBindingRecords table) =>
                    table.provider.equals(id.key) &
                    table.mediaKind.equals(identity.mediaKind) &
                    table.externalMediaId.equals(id.value!),
              ))
              .getSingleOrNull();
      if (binding != null && !binding.quarantined) matches.add(binding.localId);
    }

    if (matches.length > 1) {
      final String first = matches.first;
      await _recordIdentityConflictLocked(
        localId: first,
        incoming: identity.toJson(),
        matches: matches,
      );
      return first;
    }

    final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final String localId = matches.isEmpty ? _uuid.v7() : matches.single;
    final CanonicalMediaRecord? existing =
        await (database.select(database.canonicalMediaRecords)..where(
              (CanonicalMediaRecords table) => table.localId.equals(localId),
            ))
            .getSingleOrNull();
    MediaItem canonicalMedia = mediaItem.copyWith(
      externalIds: identity.mergeExternalIds(mediaItem.externalIds),
    );
    if (existing != null) {
      try {
        canonicalMedia = _mergePresentationMetadata(
          MediaItem.fromJson(_jsonMap(existing.mediaJson)),
          canonicalMedia,
          identity,
        );
      } on Object {
        // Replace only the corrupt cached presentation row.
      }
    }
    final String canonicalMediaJson = jsonEncode(canonicalMedia.toJson());
    if (existing == null || existing.mediaJson != canonicalMediaJson) {
      await database
          .into(database.canonicalMediaRecords)
          .insertOnConflictUpdate(
            CanonicalMediaRecordsCompanion.insert(
              localId: localId,
              mediaKind: identity.mediaKind,
              mediaJson: canonicalMediaJson,
              createdAtMs: existing?.createdAtMs ?? now,
              updatedAtMs: now,
            ),
          );
    }

    if (identity.localId.trim().isNotEmpty &&
        !identity.localId.endsWith(':unresolved')) {
      await database
          .into(database.mediaAliasRecords)
          .insertOnConflictUpdate(
            MediaAliasRecordsCompanion.insert(
              alias: identity.localId,
              localId: localId,
              createdAtMs: now,
            ),
          );
    }
    if (mediaItem.id.trim().isNotEmpty) {
      await database
          .into(database.mediaAliasRecords)
          .insertOnConflictUpdate(
            MediaAliasRecordsCompanion.insert(
              alias: mediaItem.id,
              localId: localId,
              createdAtMs: now,
            ),
          );
    }
    for (final MapEntry<String, int?> id in ids.entries) {
      if (id.value == null || id.value! <= 0) continue;
      await _upsertBindingLocked(
        localId: localId,
        provider: id.key,
        mediaKind: identity.mediaKind,
        externalMediaId: id.value!,
        evidence: 'verified_external_id',
      );
    }
    return localId;
  }

  MediaItem _mergePresentationMetadata(
    MediaItem cached,
    MediaItem incoming,
    MediaIdentity identity,
  ) {
    final int cachedRank = _metadataProviderRank(cached.sourceProvider);
    final int incomingRank = _metadataProviderRank(incoming.sourceProvider);
    final bool incomingPreferred = incomingRank >= cachedRank;

    String choose(String oldValue, String nextValue) {
      final String oldTrimmed = oldValue.trim();
      final String nextTrimmed = nextValue.trim();
      if (nextTrimmed.isEmpty) return oldValue;
      if (oldTrimmed.isEmpty ||
          _isTechnicalMediaTitle(oldTrimmed) ||
          oldTrimmed == 'No AniList description yet.') {
        return nextValue;
      }
      return incomingPreferred ? nextValue : oldValue;
    }

    int chooseInt(int oldValue, int nextValue) =>
        nextValue > 0 && (oldValue <= 0 || incomingPreferred)
        ? nextValue
        : oldValue;
    double chooseDouble(double oldValue, double nextValue) =>
        nextValue > 0 && (oldValue <= 0 || incomingPreferred)
        ? nextValue
        : oldValue;
    int? chooseNullableInt(int? oldValue, int? nextValue) =>
        nextValue != null &&
            nextValue > 0 &&
            (oldValue == null || oldValue <= 0 || incomingPreferred)
        ? nextValue
        : oldValue;
    final List<String> aliases = <String>{
      ...cached.aliases.where((String value) => value.trim().isNotEmpty),
      ...incoming.aliases.where((String value) => value.trim().isNotEmpty),
    }.toList(growable: false);
    final List<String> genres = <String>{
      ...cached.genres,
      ...incoming.genres,
    }.where((String value) => value.trim().isNotEmpty).toList(growable: false);
    return MediaItem(
      id: cached.id.trim().isNotEmpty ? cached.id : incoming.id,
      title: choose(cached.title, incoming.title),
      originalTitle: choose(cached.originalTitle, incoming.originalTitle),
      overview: choose(cached.overview, incoming.overview),
      type: incomingPreferred ? incoming.type : cached.type,
      year: chooseInt(cached.year, incoming.year),
      posterUrl: choose(cached.posterUrl, incoming.posterUrl),
      backdropUrl: choose(cached.backdropUrl, incoming.backdropUrl),
      rating: chooseDouble(cached.rating, incoming.rating),
      genres: genres,
      sourceProvider: incomingPreferred
          ? incoming.sourceProvider
          : cached.sourceProvider,
      externalIds: identity.mergeExternalIds(
        ContentSafetyPolicy.mergeClassifications(
          cached.externalIds,
          mergeAiringMetadata(cached.externalIds, incoming.externalIds),
        ),
      ),
      runtimeMinutes: chooseNullableInt(
        cached.runtimeMinutes,
        incoming.runtimeMinutes,
      ),
      episodeCount: chooseNullableInt(
        cached.episodeCount,
        incoming.episodeCount,
      ),
      seasons:
          incoming.seasons.isNotEmpty &&
              (cached.seasons.isEmpty || incomingPreferred)
          ? incoming.seasons
          : cached.seasons,
      statusLabel: choose(cached.statusLabel, incoming.statusLabel),
      aliases: aliases,
      originalLanguage: choose(
        cached.originalLanguage,
        incoming.originalLanguage,
      ),
      trailer:
          incoming.trailer != null &&
              (cached.trailer == null || incomingPreferred)
          ? incoming.trailer
          : cached.trailer,
    );
  }

  int _metadataProviderRank(String provider) {
    final String normalized = provider.trim().toLowerCase();
    if (normalized.contains('anilist')) return 4;
    if (normalized.contains('myanimelist') || normalized == 'mal') return 3;
    if (normalized.contains('shikimori')) return 2;
    return 1;
  }

  bool _isTechnicalMediaTitle(String title) {
    final String value = title.trim();
    if (value.isEmpty || value.toLowerCase() == 'saved media') return true;
    return RegExp(
      r'^(anime|manga)\s*#\d+$',
      caseSensitive: false,
    ).hasMatch(value);
  }

  Future<bool> _upsertBindingLocked({
    required String localId,
    required String provider,
    required String mediaKind,
    required int externalMediaId,
    required String evidence,
    int? providerEntryId,
    int? verifiedAtMs,
    bool? quarantined,
  }) async {
    final ProviderBindingRecord? byExternal =
        await (database.select(database.providerBindingRecords)..where(
              (ProviderBindingRecords table) =>
                  table.provider.equals(provider) &
                  table.mediaKind.equals(mediaKind) &
                  table.externalMediaId.equals(externalMediaId),
            ))
            .getSingleOrNull();
    if (byExternal != null && byExternal.localId != localId) {
      await _recordIdentityConflictLocked(
        localId: localId,
        incoming: <String, Object>{provider: externalMediaId},
        matches: <String>{localId, byExternal.localId},
      );
      return false;
    }
    final ProviderBindingRecord? byLocal =
        await (database.select(database.providerBindingRecords)..where(
              (ProviderBindingRecords table) =>
                  table.localId.equals(localId) &
                  table.provider.equals(provider),
            ))
            .getSingleOrNull();
    if (byLocal != null && byLocal.externalMediaId != externalMediaId) {
      await _recordIdentityConflictLocked(
        localId: localId,
        incoming: <String, Object>{provider: externalMediaId},
        matches: <String>{localId},
      );
      return false;
    }
    final bool acceptsIncomingMetadata =
        byLocal == null ||
        verifiedAtMs == null ||
        verifiedAtMs >= byLocal.verifiedAtMs;
    final effectiveEvidence =
        byLocal?.evidence == 'authenticated_provider_snapshot' &&
            evidence == 'verified_external_id'
        ? byLocal!.evidence
        : evidence;
    await database
        .into(database.providerBindingRecords)
        .insertOnConflictUpdate(
          ProviderBindingRecordsCompanion(
            id: byLocal == null
                ? const Value<int>.absent()
                : Value<int>(byLocal.id),
            localId: Value<String>(localId),
            provider: Value<String>(provider),
            mediaKind: Value<String>(mediaKind),
            externalMediaId: Value<int>(externalMediaId),
            providerEntryId: Value<int?>(
              acceptsIncomingMetadata
                  ? providerEntryId ?? byLocal?.providerEntryId
                  : byLocal.providerEntryId,
            ),
            evidence: Value<String>(
              acceptsIncomingMetadata ? effectiveEvidence : byLocal.evidence,
            ),
            verifiedAtMs: Value<int>(
              acceptsIncomingMetadata
                  ? verifiedAtMs ??
                        DateTime.now().toUtc().millisecondsSinceEpoch
                  : byLocal.verifiedAtMs,
            ),
            quarantined: Value<bool>(
              acceptsIncomingMetadata
                  ? quarantined ?? false
                  : byLocal.quarantined,
            ),
          ),
        );
    return true;
  }

  Future<void> _recordIdentityConflictLocked({
    required String localId,
    required Map<String, dynamic> incoming,
    required Set<String> matches,
  }) async {
    final String localValueJson = jsonEncode(matches.toList()..sort());
    final LibraryConflictRecord? duplicate =
        await (database.select(database.libraryConflictRecords)..where(
              (LibraryConflictRecords table) =>
                  table.fieldName.equals('identity') &
                  table.state.equals('open') &
                  table.localValueJson.equals(localValueJson),
            ))
            .getSingleOrNull();
    if (duplicate != null) return;
    final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await database
        .into(database.libraryConflictRecords)
        .insert(
          LibraryConflictRecordsCompanion.insert(
            conflictId: _uuid.v7(),
            localId: localId,
            fieldName: 'identity',
            localValueJson: localValueJson,
            incomingValueJson: jsonEncode(incoming),
            createdAtMs: now,
          ),
        );
  }

  Future<String?> _localIdForPlaybackAlias(String mediaId) async {
    final identity = MediaIdentity.fromExternalIds(const {}, mediaId: mediaId);
    if (identity.hasProviderId) {
      final blocked =
          await (database.select(database.providerBindingRecords)..where(
                (t) =>
                    t.quarantined.equals(true) &
                    t.mediaKind.equals(identity.mediaKind) &
                    ((t.provider.equals('anilist') &
                            t.externalMediaId.equals(
                              identity.anilistId ?? -1,
                            )) |
                        (t.provider.equals('mal') &
                            t.externalMediaId.equals(identity.malId ?? -1)) |
                        (t.provider.equals('shikimori') &
                            t.externalMediaId.equals(
                              identity.shikimoriId ?? -1,
                            ))),
              ))
              .get();
      if (blocked.isNotEmpty) return null;
    }
    return await _localIdForAlias(mediaId) ??
        await _localIdForIdentityLocked(identity);
  }

  Future<String?> _localIdForAlias(String alias) async {
    final mapped = await (database.select(
      database.mediaAliasRecords,
    )..where((table) => table.alias.equals(alias))).getSingleOrNull();
    if (mapped != null) return mapped.localId;
    final CanonicalMediaRecord? direct =
        await (database.select(database.canonicalMediaRecords)..where(
              (CanonicalMediaRecords table) => table.localId.equals(alias),
            ))
            .getSingleOrNull();
    if (direct != null) return direct.localId;
    return null;
  }

  Future<String?> _localIdForIdentityLocked(MediaIdentity identity) async {
    final String? direct = await _localIdForAlias(identity.localId);
    if (direct != null) return direct;
    final Map<String, int?> candidates = <String, int?>{
      TrackerSource.anilist.name: identity.anilistId,
      TrackerSource.mal.name: identity.malId,
      TrackerSource.shikimori.name: identity.shikimoriId,
    };
    for (final MapEntry<String, int?> candidate in candidates.entries) {
      final int? id = candidate.value;
      if (id == null || id <= 0) continue;
      final ProviderBindingRecord? binding =
          await (database.select(database.providerBindingRecords)..where(
                (ProviderBindingRecords table) =>
                    table.provider.equals(candidate.key) &
                    table.mediaKind.equals(identity.mediaKind) &
                    table.externalMediaId.equals(id) &
                    table.quarantined.equals(false),
              ))
              .getSingleOrNull();
      if (binding != null) return binding.localId;
    }
    return null;
  }

  MediaItem _placeholderMedia(MediaIdentity identity, {String? mediaId}) =>
      MediaItem(
        id: mediaId ?? identity.localId,
        title: 'Saved media',
        originalTitle: '',
        overview: '',
        type: MediaType.anime,
        year: 0,
        posterUrl: '',
        backdropUrl: '',
        rating: 0,
        genres: const <String>[],
        sourceProvider: 'MiruShin Local',
        externalIds: identity.mergeExternalIds(const <String, String>{}),
        statusLabel: '',
      );
}
