part of '../canonical_library_repository.dart';

/// Places in episodes and the chosen streams.
extension LibraryPlayback on CanonicalLibraryRepository {
  /// Raw episode aliases that cannot yet be attached to an exact canonical
  /// media id (for example an addon source episode) also belong in SQLite, never
  /// NSUserDefaults. Exact identities continue to use EpisodeStateRecords.
  Future<Map<String, dynamic>> loadLocalEpisodeProgress() async {
    await initialize();
    final LegacyBucketRecord? row =
        await (database.select(database.legacyBucketRecords)..where(
              (LegacyBucketRecords table) =>
                  table.bucket.equals('local.episodeProgress.v2'),
            ))
            .getSingleOrNull();
    if (row == null || row.valueJson.isEmpty) return <String, dynamic>{};
    try {
      final Object? decoded = jsonDecode(row.valueJson);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } on Object {
      return <String, dynamic>{};
    }
  }

  Future<void> saveLocalEpisodeProgress(Map<String, dynamic> values) =>
      _writeBucket('local.episodeProgress.v2', values);

  /// Patch one compatibility checkpoint atomically in SQLite. Playback must
  /// not copy/JSON-encode the entire episode history on the UI isolate for
  /// every five-second tick or race another alias checkpoint's full save.
  Future<void> saveLocalEpisodeCheckpoint(
    String key,
    Map<String, dynamic> checkpoint,
  ) async {
    await initialize();
    // Replace this key before merging: EpisodeProgress.toJson omits false
    // completion/unknown duration, which must not inherit the previous values.
    await database.customUpdate(
      '''INSERT INTO legacy_bucket_records (bucket, value_json, updated_at_ms)
         VALUES (?, ?, ?)
         ON CONFLICT(bucket) DO UPDATE SET
           value_json = json_patch(
             json_patch(
               CASE WHEN json_valid(legacy_bucket_records.value_json)
                 THEN legacy_bucket_records.value_json ELSE '{}' END,
               json_object(?, NULL)),
             excluded.value_json),
           updated_at_ms = excluded.updated_at_ms''',
      variables: [
        const Variable<String>('local.episodeProgress.v2'),
        Variable<String>(jsonEncode({key: checkpoint})),
        Variable<int>(DateTime.now().toUtc().millisecondsSinceEpoch),
        Variable<String>(key),
      ],
      updates: {database.legacyBucketRecords},
    );
  }

  Future<CanonicalEpisodeProgress?> loadEpisodeProgress({
    required String mediaId,
    required int season,
    required double episode,
    int watchCycle = 0,
  }) async {
    await initialize();
    final String? localId = await _localIdForPlaybackAlias(mediaId);
    if (localId == null) return null;
    final EpisodeStateRecord? row =
        await (database.select(database.episodeStateRecords)..where(
              (EpisodeStateRecords table) =>
                  table.localId.equals(localId) &
                  table.seasonNumber.equals(season) &
                  table.episodeNumber.equals(episode) &
                  table.watchCycle.equals(watchCycle),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    return CanonicalEpisodeProgress(
      positionSeconds: row.positionSeconds,
      durationSeconds: row.durationSeconds,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        row.updatedAtMs,
        isUtc: true,
      ),
      completed: row.completed,
      watchCycle: row.watchCycle,
    );
  }

  /// Observe only this title's checkpoints, not the whole playback history.
  /// Exact, verified provider bindings also work before an alias is created.
  Stream<Map<(int, double), CanonicalEpisodeProgress>> watchEpisodeProgress(
    String mediaId, {
    int watchCycle = 0,
  }) async* {
    await initialize();
    final identity = MediaIdentity.fromExternalIds(const {}, mediaId: mediaId);
    final query = database.customSelect(
      '''SELECT e.* FROM episode_state_records e
         WHERE e.watch_cycle = ? AND NOT EXISTS (
           SELECT 1 FROM provider_binding_records
           WHERE quarantined = 1 AND media_kind = ? AND (
             (provider = 'anilist' AND external_media_id = ?) OR
             (provider = 'mal' AND external_media_id = ?) OR
             (provider = 'shikimori' AND external_media_id = ?)
           )
         ) AND (
           e.local_id = ? OR e.local_id IN (
             SELECT local_id FROM media_alias_records WHERE alias = ?
           ) OR e.local_id IN (
             SELECT local_id FROM provider_binding_records
             WHERE quarantined = 0 AND media_kind = ? AND (
               (provider = 'anilist' AND external_media_id = ?) OR
               (provider = 'mal' AND external_media_id = ?) OR
               (provider = 'shikimori' AND external_media_id = ?)
             )
           )
         )''',
      variables: [
        Variable<int>(watchCycle),
        Variable<String>(identity.mediaKind),
        Variable<int>(identity.anilistId ?? -1),
        Variable<int>(identity.malId ?? -1),
        Variable<int>(identity.shikimoriId ?? -1),
        Variable<String>(mediaId),
        Variable<String>(mediaId),
        Variable<String>(identity.mediaKind),
        Variable<int>(identity.anilistId ?? -1),
        Variable<int>(identity.malId ?? -1),
        Variable<int>(identity.shikimoriId ?? -1),
      ],
      readsFrom: {
        database.episodeStateRecords,
        database.mediaAliasRecords,
        database.providerBindingRecords,
      },
    );
    yield* database
        .trackReadStream(query.watch())
        .map(
          (rows) => {
            for (final row in rows)
              (
                row.read<int>('season_number'),
                row.read<double>('episode_number'),
              ): CanonicalEpisodeProgress(
                positionSeconds: row.read<int>('position_seconds'),
                durationSeconds: row.readNullable<int>('duration_seconds'),
                updatedAt: DateTime.fromMillisecondsSinceEpoch(
                  row.read<int>('updated_at_ms'),
                  isUtc: true,
                ),
                completed: row.read<bool>('completed'),
                watchCycle: row.read<int>('watch_cycle'),
              ),
          },
        );
  }

  Future<void> saveEpisodeProgress({
    required String mediaId,
    required int season,
    required double episode,
    required int positionSeconds,
    int? durationSeconds,
    bool completed = false,
    int watchCycle = 0,
    MediaItem? mediaItem,
    bool recordActivity = true,
    bool onlyIfMissing = false,
    DateTime? occurredAt,
  }) async {
    await initialize();
    await database.transaction(() async {
      String? localId = await _localIdForAlias(mediaId);
      if (localId == null) {
        final MediaIdentity identity = MediaIdentity.fromExternalIds(
          mediaItem?.externalIds ?? const <String, String>{},
          mediaId: mediaId,
        );
        localId = await _resolveOrCreateMediaLocked(
          identity: identity,
          mediaItem: mediaItem ?? _placeholderMedia(identity, mediaId: mediaId),
        );
      }
      final int now = (occurredAt ?? DateTime.now())
          .toUtc()
          .millisecondsSinceEpoch;
      final String id = '$localId:$watchCycle:$season:$episode';
      final EpisodeStateRecord? previous =
          await (database.select(database.episodeStateRecords)..where(
                (EpisodeStateRecords table) => table.episodeStateId.equals(id),
              ))
              .getSingleOrNull();
      // Compatibility migration must not replay stale source/device state
      // over a newer canonical checkpoint (including an intentional reset).
      if (onlyIfMissing && previous != null) return;
      // Opening a watched episode again moves its position, nothing more.
      final bool watched = completed || previous?.completed == true;
      await database
          .into(database.episodeStateRecords)
          .insertOnConflictUpdate(
            EpisodeStateRecordsCompanion.insert(
              episodeStateId: id,
              localId: localId,
              seasonNumber: season,
              episodeNumber: episode,
              positionSeconds: Value<int>(positionSeconds.clamp(0, 0x7fffffff)),
              durationSeconds: Value<int?>(durationSeconds),
              completed: Value<bool>(watched),
              watchCycle: Value<int>(watchCycle),
              updatedAtMs: now,
            ),
          );
      final bool completedNow = completed && previous?.completed != true;
      final bool checkpointDue =
          previous == null ||
          completedNow ||
          (positionSeconds - previous.positionSeconds).abs() >= 30 ||
          now - previous.updatedAtMs >=
              const Duration(minutes: 1).inMilliseconds;
      if (checkpointDue) {
        await _appendOperationLocked(
          LibraryOperationDraft(
            localId: localId,
            originKind: LibraryOriginKind.player,
            intent: completedNow
                ? LibraryMutationIntent.episodeCompleted
                : LibraryMutationIntent.progress,
            fields: <String>{'episodeProgress'},
            before: <String, dynamic>{
              if (previous != null)
                'episode': <String, dynamic>{
                  'season': previous.seasonNumber,
                  'episode': previous.episodeNumber,
                  'positionSeconds': previous.positionSeconds,
                  'durationSeconds': previous.durationSeconds,
                  'completed': previous.completed,
                  'watchCycle': previous.watchCycle,
                },
            },
            after: <String, dynamic>{
              'episode': <String, dynamic>{
                'season': season,
                'episode': episode,
                'positionSeconds': positionSeconds,
                'durationSeconds': durationSeconds,
                'completed': watched,
                'watchCycle': watchCycle,
              },
            },
            targets: const <String>{},
            occurredAt: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
            title: mediaItem?.title,
            visibleInLog: recordActivity && completedNow,
          ),
        );
      }
    });
  }

  Future<CanonicalStreamPreference?> loadStreamPreference({
    required String mediaId,
  }) async {
    await initialize();
    final String? localId = await _localIdForPlaybackAlias(mediaId);
    if (localId == null) return null;
    final StreamPreferenceRecord? row =
        await (database.select(database.streamPreferenceRecords)..where(
              (StreamPreferenceRecords table) =>
                  table.localId.equals(localId) & table.seasonNumber.isNull(),
            ))
            .getSingleOrNull();
    if (row == null) return null;
    return CanonicalStreamPreference(
      addonId: row.addonId,
      sourceId: row.sourceId,
      serverId: row.serverId,
      serverTitle: row.serverTitle,
      voiceoverId: row.voiceoverId,
      voiceoverTitle: row.voiceoverTitle,
      qualityId: row.qualityId,
      qualityLabel: row.qualityLabel,
    );
  }

  Future<void> saveStreamPreference({
    required MediaIdentity identity,
    required MediaItem mediaItem,
    required CanonicalStreamPreference preference,
    bool recordActivity = true,
  }) async {
    await initialize();
    await database.transaction(() async {
      final String localId = await _resolveOrCreateMediaLocked(
        identity: identity,
        mediaItem: mediaItem,
      );
      final int now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final StreamPreferenceRecord? previous =
          await (database.select(database.streamPreferenceRecords)..where(
                (StreamPreferenceRecords table) =>
                    table.preferenceId.equals('$localId:title'),
              ))
              .getSingleOrNull();
      await database
          .into(database.streamPreferenceRecords)
          .insertOnConflictUpdate(
            StreamPreferenceRecordsCompanion.insert(
              preferenceId: '$localId:title',
              localId: localId,
              addonId: Value<String>(preference.addonId),
              sourceId: Value<String>(preference.sourceId),
              serverId: Value<String>(preference.serverId),
              serverTitle: Value<String>(preference.serverTitle),
              voiceoverId: Value<String>(preference.voiceoverId),
              voiceoverTitle: Value<String>(preference.voiceoverTitle),
              qualityId: Value<String>(preference.qualityId),
              qualityLabel: Value<String>(preference.qualityLabel),
              updatedAtMs: now,
            ),
          );
      final bool changed =
          previous == null ||
          previous.addonId != preference.addonId ||
          previous.sourceId != preference.sourceId ||
          previous.serverId != preference.serverId ||
          previous.serverTitle != preference.serverTitle ||
          previous.voiceoverId != preference.voiceoverId ||
          previous.voiceoverTitle != preference.voiceoverTitle ||
          previous.qualityId != preference.qualityId ||
          previous.qualityLabel != preference.qualityLabel;
      if (changed) {
        await _appendOperationLocked(
          LibraryOperationDraft(
            localId: localId,
            originKind: LibraryOriginKind.user,
            intent: LibraryMutationIntent.streamPreference,
            fields: const <String>{'streamPreference'},
            before: <String, dynamic>{
              if (previous != null) 'preference': _streamRowJson(previous),
            },
            after: <String, dynamic>{
              'preference': _streamPreferenceJson(preference),
            },
            targets: const <String>{},
            occurredAt: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
            title: mediaItem.title,
            visibleInLog: recordActivity,
          ),
        );
      }
    });
  }

  Future<void> saveStreamPreferenceByMediaId({
    required String mediaId,
    required MediaType mediaType,
    required CanonicalStreamPreference preference,
    String title = 'Saved media',
    bool recordActivity = true,
  }) {
    final MediaIdentity identity = MediaIdentity.fromExternalIds(
      const <String, String>{},
      mediaId: mediaId,
    );
    return saveStreamPreference(
      identity: identity,
      mediaItem: MediaItem(
        id: mediaId,
        title: title,
        originalTitle: '',
        overview: '',
        type: mediaType,
        year: 0,
        posterUrl: '',
        backdropUrl: '',
        rating: 0,
        genres: const <String>[],
        sourceProvider: 'MiruShin Local',
        externalIds: identity.mergeExternalIds(const <String, String>{}),
        statusLabel: '',
      ),
      preference: preference,
      recordActivity: recordActivity,
    );
  }
}

Map<String, dynamic> _streamRowJson(StreamPreferenceRecord value) =>
    <String, dynamic>{
      'addonId': value.addonId,
      'sourceId': value.sourceId,
      'serverId': value.serverId,
      'serverTitle': value.serverTitle,
      'voiceoverId': value.voiceoverId,
      'voiceoverTitle': value.voiceoverTitle,
      'qualityId': value.qualityId,
      'qualityLabel': value.qualityLabel,
    };

Map<String, dynamic> _streamPreferenceJson(CanonicalStreamPreference value) =>
    <String, dynamic>{
      'addonId': value.addonId,
      'sourceId': value.sourceId,
      'serverId': value.serverId,
      'serverTitle': value.serverTitle,
      'voiceoverId': value.voiceoverId,
      'voiceoverTitle': value.voiceoverTitle,
      'qualityId': value.qualityId,
      'qualityLabel': value.qualityLabel,
    };

Object? _episodeCheckpointValue(Object? value) {
  if (value is! Map) return null;
  return <String, dynamic>{
    'season': (value['season'] as num?)?.toInt() ?? 1,
    'episode': (value['episode'] as num?)?.toDouble() ?? 1,
    'watchCycle': (value['watchCycle'] as num?)?.toInt() ?? 0,
    'positionSeconds': (value['positionSeconds'] as num?)?.toInt() ?? 0,
    'completed': value['completed'] == true,
  };
}

String? _episodeRevisionKey(Object? value) {
  if (value is! Map) return null;
  final cycle = (value['watchCycle'] as num?)?.toInt() ?? 0;
  final season = (value['season'] as num?)?.toInt() ?? 1;
  final episode = (value['episode'] as num?)?.toDouble() ?? 1;
  return 'episodeProgress:$cycle:$season:$episode';
}

Map<String, dynamic> _episodeRowCheckpoint(EpisodeStateRecord row) => {
  'season': row.seasonNumber,
  'episode': row.episodeNumber,
  'positionSeconds': row.positionSeconds,
  'durationSeconds': row.durationSeconds,
  'completed': row.completed,
  'watchCycle': row.watchCycle,
};
