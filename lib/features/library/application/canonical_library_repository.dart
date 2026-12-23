import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/content/content_safety_policy.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/anime_airing.dart';
import '../../../shared/models/library_item.dart';
import '../../../shared/models/media_item.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/data/tracking_sync_store.dart';
import '../../tracking/domain/provider_field_projection.dart';
import '../../tracking/domain/tracker_models.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../data/canonical_library_database.dart';
import '../domain/canonical_library_models.dart';
import '../domain/library_export_snapshot.dart';
import 'tracking_state_decoder.dart';

part 'library_import_repository.dart';
part 'canonical_library/library_media.dart';
part 'canonical_library/library_media_merge.dart';
part 'canonical_library/library_states.dart';
part 'canonical_library/library_operations.dart';
part 'canonical_library/library_activity.dart';
part 'canonical_library/library_accounts.dart';
part 'canonical_library/library_provider_reconcile.dart';
part 'canonical_library/library_provider_snapshots.dart';
part 'canonical_library/library_deliveries.dart';
part 'canonical_library/library_delivery_recovery.dart';
part 'canonical_library/library_conflicts.dart';
part 'canonical_library/library_history_repair.dart';
part 'canonical_library/library_playback.dart';
part 'canonical_library/library_legacy_import.dart';
part 'canonical_library/library_values.dart';

class LibraryWorkspaceScope {
  const LibraryWorkspaceScope({
    required this.workspaceId,
    required this.databaseName,
    required this.replicaNamespace,
    required this.importsLegacyData,
    this.legacyDatabaseName,
  });

  final String workspaceId;
  final String databaseName;
  final String replicaNamespace;
  final bool importsLegacyData;
  final String? legacyDatabaseName;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LibraryWorkspaceScope &&
          workspaceId == other.workspaceId &&
          databaseName == other.databaseName &&
          replicaNamespace == other.replicaNamespace &&
          importsLegacyData == other.importsLegacyData &&
          legacyDatabaseName == other.legacyDatabaseName;

  @override
  int get hashCode => Object.hash(
    workspaceId,
    databaseName,
    replicaNamespace,
    importsLegacyData,
    legacyDatabaseName,
  );
}

final libraryWorkspaceScopeProvider = Provider<LibraryWorkspaceScope>((
  Ref ref,
) {
  final SettingsState settings = ref.watch(settingsProvider);
  // Signing out disconnects providers, but the user's last selected Local
  // Library must remain available offline. A fresh install with no selected
  // account still receives the independent `local` workspace.
  final int? activeId =
      settings.anilistViewerId ?? settings.selectedLibraryAniListId;
  final int? savedOwnerId = settings.canonicalLibraryOwnerAniListId;
  final int? ownerId =
      savedOwnerId ??
      (settings.anilistSavedAccounts.isNotEmpty
          ? settings.anilistSavedAccounts.first.viewerId
          : activeId);
  if (activeId != null && activeId == ownerId) {
    return LibraryWorkspaceScope(
      workspaceId: 'anilist:$activeId',
      databaseName: kIsWeb
          ? 'mirushin_canonical_library_v1'
          : 'mirushin_canonical_library_anilist_${activeId}_v1',
      replicaNamespace: 'anilist-$activeId',
      importsLegacyData: true,
      legacyDatabaseName: kIsWeb ? null : 'mirushin_canonical_library_v1',
    );
  }
  if (activeId != null) {
    return LibraryWorkspaceScope(
      workspaceId: 'anilist:$activeId',
      databaseName: 'mirushin_canonical_library_anilist_${activeId}_v1',
      replicaNamespace: 'anilist-$activeId',
      importsLegacyData: false,
    );
  }
  if (ownerId != null) {
    return const LibraryWorkspaceScope(
      workspaceId: 'local',
      databaseName: 'mirushin_canonical_library_local_v1',
      replicaNamespace: 'local',
      importsLegacyData: false,
    );
  }
  final bool canImportUnownedLegacyLibrary = ownerId == null;
  return LibraryWorkspaceScope(
    workspaceId: 'local',
    databaseName: kIsWeb
        ? 'mirushin_canonical_library_v1'
        : 'mirushin_canonical_library_local_v1',
    replicaNamespace: 'local',
    // If an AniList owner is known, the old unscoped database belongs to that
    // account even while it is signed out. Opening the local workspace must
    // never move or import another account's library.
    importsLegacyData: canImportUnownedLegacyLibrary,
    legacyDatabaseName: kIsWeb || !canImportUnownedLegacyLibrary
        ? null
        : 'mirushin_canonical_library_v1',
  );
});

typedef CanonicalLibraryDatabaseFactory =
    CanonicalLibraryDatabase Function(String name, String? legacyName);

final canonicalLibraryDatabaseFactoryProvider =
    Provider<CanonicalLibraryDatabaseFactory>(
      (Ref ref) =>
          (String name, String? legacyName) =>
              CanonicalLibraryDatabase(null, name, legacyName),
    );

/// Owns the shutdown of every workspace database opened during this process.
///
/// Riverpod disposal callbacks are synchronous, while Drift closes its native
/// database isolate asynchronously. Awaiting this registry from the desktop
/// exit handshake prevents the Dart VM from running sqlite statement
/// finalizers after the native connection has already been torn down.
class CanonicalLibraryDatabaseRegistry {
  final Set<CanonicalLibraryDatabase> _databases = <CanonicalLibraryDatabase>{};
  final Map<CanonicalLibraryDatabase, Future<void>> _closing =
      <CanonicalLibraryDatabase, Future<void>>{};
  Future<void>? _shutdown;
  bool _acceptingDatabases = true;

  bool get isShuttingDown => !_acceptingDatabases;

  void register(CanonicalLibraryDatabase database) {
    if (isShuttingDown) {
      throw StateError('Cannot open a library database during shutdown.');
    }
    if (_closing.containsKey(database)) return;
    _databases.add(database);
  }

  Future<void> close(CanonicalLibraryDatabase database) {
    return _closing.putIfAbsent(database, () async {
      _databases.remove(database);
      await database.close();
    });
  }

  Future<void> closeAll() {
    final Future<void>? shutdown = _shutdown;
    if (shutdown != null) return shutdown;
    _acceptingDatabases = false;
    final List<CanonicalLibraryDatabase> databases = _databases.toList(
      growable: false,
    );
    for (final database in databases) {
      close(database);
    }
    // A provider may already have started closing its DB. It is no longer in
    // _databases, but native exit must still wait for its isolate/read pool.
    return _shutdown = Future.wait<void>(
      _closing.values,
      eagerError: false,
    ).then((_) {});
  }
}

final canonicalLibraryDatabaseRegistryProvider =
    Provider<CanonicalLibraryDatabaseRegistry>(
      (Ref ref) => CanonicalLibraryDatabaseRegistry(),
    );

final _canonicalLibraryDatabaseByNameProvider =
    Provider.family<
      CanonicalLibraryDatabase,
      ({String name, String? legacyName})
    >((Ref ref, ({String name, String? legacyName}) paths) {
      final CanonicalLibraryDatabaseRegistry registry = ref.watch(
        canonicalLibraryDatabaseRegistryProvider,
      );
      if (registry.isShuttingDown) {
        throw StateError('Cannot open a library database during shutdown.');
      }
      final CanonicalLibraryDatabase database = ref.watch(
        canonicalLibraryDatabaseFactoryProvider,
      )(paths.name, paths.legacyName);
      registry.register(database);
      ref.onDispose(() => unawaited(registry.close(database)));
      return database;
    });

final canonicalLibraryDatabaseProvider = Provider<CanonicalLibraryDatabase>((
  Ref ref,
) {
  final LibraryWorkspaceScope scope = ref.watch(libraryWorkspaceScopeProvider);
  // Account switches can leave an in-flight tracker delivery using the previous
  // workspace for a few milliseconds. The per-name provider keeps that DB
  // alive until the root ProviderContainer shuts down instead of closing its
  // isolate channel underneath the operation.
  return ref.watch(
    _canonicalLibraryDatabaseByNameProvider((
      name: scope.databaseName,
      legacyName: scope.legacyDatabaseName,
    )),
  );
});

final canonicalLibraryRepositoryProvider = Provider<CanonicalLibraryRepository>(
  (Ref ref) {
    final LibraryWorkspaceScope scope = ref.watch(
      libraryWorkspaceScopeProvider,
    );
    return CanonicalLibraryRepository(
      ref.watch(canonicalLibraryDatabaseProvider),
      workspaceId: scope.workspaceId,
      replicaNamespace: scope.replicaNamespace,
      importsLegacyData: scope.importsLegacyData,
    );
  },
);

final libraryActivityProvider =
    StreamProvider.autoDispose<List<LibraryActivityEvent>>((Ref ref) {
      return ref.watch(canonicalLibraryRepositoryProvider).watchActivity();
    });

final libraryConflictsProvider =
    StreamProvider.autoDispose<List<CanonicalLibraryConflict>>((Ref ref) {
      return ref.watch(canonicalLibraryRepositoryProvider).watchConflicts();
    });

final pendingProviderAccountPreviewsProvider =
    FutureProvider.autoDispose<List<ProviderAccountPreview>>((Ref ref) {
      return ref
          .watch(canonicalLibraryRepositoryProvider)
          .pendingAccountPreviews();
    });

class CanonicalLibraryRepository {
  CanonicalLibraryRepository(
    this.database, {
    Uuid uuid = const Uuid(),
    this.workspaceId = 'legacy',
    this.replicaNamespace = 'legacy',
    this.importsLegacyData = true,
  }) : _uuid = uuid;

  final CanonicalLibraryDatabase database;
  final Uuid _uuid;
  final String workspaceId;
  final String replicaNamespace;
  final bool importsLegacyData;
  Future<void>? _initialization;
  final _trackingStateDecoder = TrackingStateDecoder();

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    await database.customSelect('SELECT 1').getSingle();
    await _ensureDeviceId();
  }

  Future<String> deviceId() async {
    await initialize();
    final LegacyBucketRecord? row =
        await (database.select(database.legacyBucketRecords)..where(
              (LegacyBucketRecords table) =>
                  table.bucket.equals('meta.deviceId'),
            ))
            .getSingleOrNull();
    if (row != null && row.valueJson.trim().isNotEmpty) return row.valueJson;
    return _ensureDeviceId();
  }

  Future<String> _ensureDeviceId() async {
    final LegacyBucketRecord? existing =
        await (database.select(database.legacyBucketRecords)..where(
              (LegacyBucketRecords table) =>
                  table.bucket.equals('meta.deviceId'),
            ))
            .getSingleOrNull();
    if (existing != null && existing.valueJson.trim().isNotEmpty) {
      return existing.valueJson;
    }
    final String id = _uuid.v7();
    await database
        .into(database.legacyBucketRecords)
        .insertOnConflictUpdate(
          LegacyBucketRecordsCompanion.insert(
            bucket: 'meta.deviceId',
            valueJson: id,
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
    return id;
  }

  Future<LibraryExportSnapshot> buildExportSnapshot() async {
    await initialize();
    return database.transaction(() async {
      final rows =
          await (database.select(database.canonicalLibraryRecords)..where(
                (t) => t.inLibrary.equals(true) & t.tombstonedAtMs.isNull(),
              ))
              .get();
      final ids = rows.map((r) => r.localId).toList();
      final media = await (database.select(
        database.canonicalMediaRecords,
      )..where((t) => t.localId.isIn(ids))).get();
      final byId = {for (final row in media) row.localId: row};
      final bindings = await (database.select(
        database.providerBindingRecords,
      )..where((t) => t.localId.isIn(ids))).get();
      final bindingsById = <String, List<ProviderBindingRecord>>{};
      for (final binding in bindings) {
        bindingsById.putIfAbsent(binding.localId, () => []).add(binding);
      }
      final entries = <LibraryExportEntry>[];
      for (final row in rows) {
        final metadata = byId[row.localId];
        if (metadata == null ||
            !{'anime', 'manga'}.contains(metadata.mediaKind)) {
          continue;
        }
        final state = UserMediaState.fromJson(_jsonMap(row.canonicalStateJson));
        final item = MediaItem.fromJson({
          ..._jsonMap(metadata.mediaJson),
          'type': metadata.mediaKind,
        });
        LibraryExportDate date(
          String field,
          LibraryExportDate stored,
          DateTime? canonical,
        ) {
          final revisions = _revisionLeaves(
            _jsonMap(row.fieldRevisionsJson)[field],
          ).map(_jsonMap).where((revision) => revision.isNotEmpty);
          final explicit = revisions.any(
            (revision) =>
                revision['origin'] != 'provider' &&
                revision['origin'] != 'migration',
          );
          final raw = state
              .providerStates[TrackerSource.anilist]
              ?.data['${field}Fuzzy'];
          if (!explicit &&
              state.source == TrackerSource.anilist &&
              raw is Map) {
            int? component(String key, int max) {
              final value = raw[key];
              return value is num && value.toInt() > 0 && value.toInt() <= max
                  ? value.toInt()
                  : null;
            }

            final year = component('year', 9999);
            final month = component('month', 12);
            final day = component('day', 31);
            // AniList's display model fills unknown month/day with 1. Recover
            // preserved fuzzy parts only while that accepted date still
            // matches canonical state, never over a newer explicit edit.
            if ((year == null && canonical == null) ||
                (year == canonical?.year &&
                    (month ?? 1) == canonical?.month &&
                    (day ?? 1) == canonical?.day)) {
              return LibraryExportDate(year: year, month: month, day: day);
            }
          }
          return stored;
        }

        entries.add(
          LibraryExportEntry(
            localId: row.localId,
            mediaItem: item,
            status: AniListListStatus.values.firstWhere(
              (status) => status.name == row.status,
              orElse: () => state.status,
            ),
            progress: row.progress,
            progressVolumes: row.progressVolumes,
            totalVolumes:
                int.tryParse(
                  item.externalIds['anilist_volumes'] ??
                      item.externalIds['volumes'] ??
                      '',
                ) ??
                0,
            repeat: row.repeatCount,
            scoreRaw: row.scoreRaw,
            notes: row.notes,
            format: state.format,
            startedAt: date(
              'startedAt',
              LibraryExportDate(
                year: row.startedYear,
                month: row.startedMonth,
                day: row.startedDay,
              ),
              state.startedAt,
            ),
            completedAt: date(
              'completedAt',
              LibraryExportDate(
                year: row.completedYear,
                month: row.completedMonth,
                day: row.completedDay,
              ),
              state.completedAt,
            ),
            providerIds: Map.unmodifiable({
              for (final binding
                  in bindingsById[row.localId] ?? <ProviderBindingRecord>[])
                if (binding.mediaKind == metadata.mediaKind &&
                    !binding.quarantined &&
                    binding.externalMediaId > 0)
                  binding.provider: binding.externalMediaId,
            }),
          ),
        );
      }
      return LibraryExportSnapshot(workspaceId: workspaceId, entries: entries);
    });
  }

  Future<Map<TrackerSource, TrackerProviderHealth>> loadHealth({
    Map<TrackerSource, String> accountIds = const {},
  }) async {
    await initialize();
    final List<ProviderHealthRecord> rows = await (database.select(
      database.providerHealthRecords,
    )..orderBy([(table) => OrderingTerm.asc(table.updatedAtMs)])).get();
    final Map<TrackerSource, TrackerProviderHealth> result =
        <TrackerSource, TrackerProviderHealth>{};
    for (final ProviderHealthRecord row in rows) {
      try {
        final Object? decoded = jsonDecode(row.healthJson);
        if (decoded is! Map<String, dynamic>) continue;
        final TrackerProviderHealth value = TrackerProviderHealth.fromJson(
          decoded,
        );
        final expectedAccount = accountIds[value.provider];
        if (expectedAccount != null &&
            value.accountId != null &&
            value.accountId != expectedAccount) {
          continue;
        }
        // A legacy unscoped row must not override this account's own state.
        if (expectedAccount != null &&
            value.accountId == null &&
            result[value.provider]?.accountId == expectedAccount) {
          continue;
        }
        result[value.provider] = value;
      } on Object {
        // Keep other providers available when one health row is corrupt.
      }
    }
    return result;
  }

  Future<void> saveHealth(
    Map<TrackerSource, TrackerProviderHealth> values,
  ) async {
    await initialize();
    await database.transaction(() async {
      for (final TrackerProviderHealth value in values.values) {
        await database
            .into(database.providerHealthRecords)
            .insertOnConflictUpdate(
              ProviderHealthRecordsCompanion.insert(
                provider: value.accountId == null
                    ? value.provider.name
                    : '${value.provider.name}:${value.accountId}',
                healthJson: jsonEncode(value.toJson()),
                updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
              ),
            );
      }
    });
  }

  Future<String?> resolveConflict({
    required String conflictId,
    required bool takeIncoming,
    required Set<TrackerSource> trackerTargets,
  }) async {
    await initialize();
    return database.transaction(() async {
      final LibraryConflictRecord conflict =
          await (database.select(database.libraryConflictRecords)..where(
                (LibraryConflictRecords table) =>
                    table.conflictId.equals(conflictId) &
                    table.state.equals('open'),
              ))
              .getSingle();
      final UserMediaField? field = _fieldFromPersistedName(conflict.fieldName);
      final bool membership = conflict.fieldName == 'membership';
      if (conflict.fieldName == 'episodeProgress') {
        return _resolveEpisodeConflictLocked(
          conflict,
          takeIncoming: takeIncoming,
        );
      }
      if (field == null && !membership) {
        await _markConflictResolvedLocked(conflictId);
        return null;
      }

      final CanonicalLibraryRecord? currentRow =
          await (database.select(database.canonicalLibraryRecords)..where(
                (CanonicalLibraryRecords table) =>
                    table.localId.equals(conflict.localId),
              ))
              .getSingleOrNull();
      final UserMediaState? current = currentRow == null
          ? null
          : UserMediaState.fromJson(_jsonMap(currentRow.canonicalStateJson));
      final UserMediaState? incoming = _stateFromConflictJson(
        conflict.incomingValueJson,
      );
      final UserMediaState? selected = takeIncoming
          ? incoming
          : (membership && currentRow?.inLibrary == false ? null : current);
      final incomingFavorite = _jsonMap(conflict.incomingValueJson)['favorite'];
      final bool selectedFavorite =
          field == UserMediaField.favorite &&
              takeIncoming &&
              incomingFavorite is bool
          ? incomingFavorite
          : currentRow?.favorite ?? false;
      UserMediaState? next = current;
      if (membership) {
        next = selected;
      } else if (selected != null) {
        next = current == null
            ? selected
            : current.apply(
                _patchFromState(selected, <UserMediaField>{field!}),
                DateTime.now().toUtc(),
              );
      }

      final DateTime now = DateTime.now().toUtc();
      if (next == null) {
        if (currentRow != null) {
          await (database.update(database.canonicalLibraryRecords)..where(
                (CanonicalLibraryRecords table) =>
                    table.localId.equals(conflict.localId),
              ))
              .write(
                CanonicalLibraryRecordsCompanion(
                  inLibrary: const Value<bool>(false),
                  tombstonedAtMs: Value<int>(now.millisecondsSinceEpoch),
                  updatedAtMs: Value<int>(now.millisecondsSinceEpoch),
                ),
              );
        }
      } else {
        await _upsertTrackingStateLocked(next);
      }

      // Once the last conflict for a local operation is resolved, its old
      // provider delivery must never run after the user's decision. Rebase
      // all fields from that pending operation onto the selected current
      // state and deliver that as a new operation instead.
      final Set<UserMediaField> fields = <UserMediaField>{?field};
      final Map<String, List<Object?>> alternateBases =
          <String, List<Object?>>{};
      final Map<String, dynamic> incomingConflictValue = _jsonMap(
        conflict.incomingValueJson,
      );
      if (incomingConflictValue.containsKey('__incomingRevision')) {
        alternateBases[conflict.fieldName] = <Object?>[
          incomingConflictValue['__incomingRevision'],
        ];
      }
      final String? staleOperationId = conflict.localOperationId;
      if (staleOperationId != null && staleOperationId.isNotEmpty) {
        final List<LibraryConflictRecord> otherOpenConflicts =
            await (database.select(database.libraryConflictRecords)..where(
                  (LibraryConflictRecords table) =>
                      table.localOperationId.equals(staleOperationId) &
                      table.state.equals('open') &
                      table.fieldName.isNotValue('episodeProgress') &
                      table.conflictId.isNotValue(conflictId),
                ))
                .get();
        if (otherOpenConflicts.isEmpty) {
          final List<SyncJournalEntry> journal = await loadJournal();
          final SyncJournalEntry? staleEntry = journal
              .where(
                (SyncJournalEntry entry) =>
                    entry.operationId == staleOperationId,
              )
              .firstOrNull;
          if (staleEntry != null) {
            fields.addAll(staleEntry.patch.fields);
            final LibraryOperationRecord? staleOperation =
                await (database.select(database.libraryOperationRecords)..where(
                      (LibraryOperationRecords table) =>
                          table.operationId.equals(staleOperationId),
                    ))
                    .getSingleOrNull();
            final Map<String, dynamic> staleBases = _jsonMap(
              staleOperation?.baseRevisionsJson,
            );
            for (final UserMediaField staleField in staleEntry.patch.fields) {
              final Object? base = staleBases[staleField.name];
              alternateBases
                  .putIfAbsent(staleField.name, () => <Object?>[])
                  .addAll(base is List ? base : <Object?>[base]);
            }
            await _writeBucketLocked(
              'tracking.journal',
              journal
                  .where(
                    (SyncJournalEntry entry) =>
                        entry.operationId != staleOperationId,
                  )
                  .map((SyncJournalEntry entry) => entry.toJson())
                  .toList(),
            );
            await (database.update(database.outboxDeliveryRecords)..where(
                  (OutboxDeliveryRecords table) =>
                      table.operationId.equals(staleOperationId) &
                      table.target.isIn(
                        TrackerSource.values.map((source) => source.name),
                      ) &
                      table.state.isIn(const <String>['pending', 'retry']),
                ))
                .write(
                  const OutboxDeliveryRecordsCompanion(
                    state: Value<String>('superseded'),
                  ),
                );
          }
        }
      }
      UserMediaPatch patch = next == null
          ? UserMediaPatch(delete: true)
          : _patchFromState(next, <UserMediaField>{
              ...fields,
              if (membership) UserMediaField.status,
            });
      final MediaIdentity? resolvedIdentity =
          next?.identity ?? current?.identity ?? incoming?.identity;
      if (resolvedIdentity == null) {
        await _markConflictResolvedLocked(conflictId);
        return null;
      }
      if (fields.contains(UserMediaField.favorite)) {
        patch = patch.mergedWith(UserMediaPatch(favorite: selectedFavorite));
        await _setFavoriteLocked(
          localId: conflict.localId,
          identity: resolvedIdentity,
          favorite: selectedFavorite,
          at: now,
          mediaItem: next?.mediaItem ?? current?.mediaItem,
        );
      }
      if (!membership && currentRow?.inLibrary == false) {
        await (database.update(
          database.canonicalLibraryRecords,
        )..where((table) => table.localId.equals(conflict.localId))).write(
          CanonicalLibraryRecordsCompanion(
            inLibrary: const Value(false),
            tombstonedAtMs: Value(currentRow?.tombstonedAtMs),
          ),
        );
      }
      await _refreshActiveIdsLocked();
      final String operationId = const Uuid().v7();
      if (trackerTargets.isNotEmpty &&
          (patch.delete ||
              patch.touchesLibraryState ||
              patch.touches(UserMediaField.favorite))) {
        List<SyncJournalEntry> journal = await loadJournal();
        journal = _mergeJournalMutation(
          journal,
          SyncJournalEntry(
            operationId: operationId,
            identity: resolvedIdentity,
            patch: patch,
            pendingTargets: trackerTargets,
            createdAt: now,
            updatedAt: now,
            mediaTitle: next?.mediaItem.title ?? current?.mediaItem.title,
          ),
        );
        await _writeBucketLocked(
          'tracking.journal',
          journal.map((SyncJournalEntry value) => value.toJson()).toList(),
        );
      }
      await _appendOperationLocked(
        LibraryOperationDraft(
          operationId: operationId,
          localId: conflict.localId,
          originKind: LibraryOriginKind.user,
          intent: next == null
              ? LibraryMutationIntent.remove
              : LibraryMutationIntent.edit,
          fields: <String>{
            conflict.fieldName,
            ...fields.map((UserMediaField value) => value.name),
          },
          before: <String, dynamic>{
            if (current != null) 'state': current.toJson(),
            if (fields.contains(UserMediaField.favorite))
              'favorite': currentRow?.favorite ?? false,
          },
          after: <String, dynamic>{
            if (next != null) 'state': next.toJson(),
            if (fields.contains(UserMediaField.favorite))
              'favorite': selectedFavorite,
          },
          targets: trackerTargets
              .map((TrackerSource value) => value.name)
              .toSet(),
          occurredAt: now,
          title: next?.mediaItem.title ?? current?.mediaItem.title,
          baseRevisionAlternatives: alternateBases,
        ),
      );
      await _markConflictResolvedLocked(conflictId);
      return operationId;
    });
  }

  Future<List<T>> _loadBucket<T>(
    String name,
    T Function(Map<String, dynamic>) decode,
  ) async {
    await initialize();
    final List<dynamic> values = await _readBucketLocked(name);
    final List<T> result = <T>[];
    for (final Object? value in values) {
      if (value is! Map) continue;
      try {
        result.add(decode(Map<String, dynamic>.from(value)));
      } on Object {
        // Isolate a corrupt legacy element.
      }
    }
    return result;
  }

  Future<List<dynamic>> _readBucketLocked(String name) async {
    final LegacyBucketRecord? row =
        await (database.select(database.legacyBucketRecords)
              ..where((LegacyBucketRecords table) => table.bucket.equals(name)))
            .getSingleOrNull();
    if (row == null || row.valueJson.isEmpty) return <dynamic>[];
    try {
      final Object? decoded = jsonDecode(row.valueJson);
      return decoded is List<dynamic> ? decoded : <dynamic>[];
    } on Object {
      return <dynamic>[];
    }
  }

  Future<void> _writeBucket(String name, Object value) async {
    await initialize();
    await database.transaction(() => _writeBucketLocked(name, value));
  }

  Future<void> _writeBucketLocked(String name, Object value) async {
    final encoded = jsonEncode(value);
    final existing = await (database.select(
      database.legacyBucketRecords,
    )..where((table) => table.bucket.equals(name))).getSingleOrNull();
    if (existing?.valueJson == encoded) return;
    await database
        .into(database.legacyBucketRecords)
        .insertOnConflictUpdate(
          LegacyBucketRecordsCompanion.insert(
            bucket: name,
            valueJson: encoded,
            updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          ),
        );
  }
}
