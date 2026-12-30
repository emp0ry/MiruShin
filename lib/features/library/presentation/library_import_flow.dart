import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../shared/models/anilist_models.dart';
import '../../../shared/models/media_item.dart';
import '../../../shared/utils/score_label.dart';
import '../../metadata/application/metadata_providers.dart'
    show anilistApiClientProvider, shikimoriClientProvider;
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/data/tracking_sync_store.dart';
import '../../tracking/domain/tracking_sync_models.dart';
import '../application/canonical_library_repository.dart';
import '../application/library_import_catalog.dart';
import '../domain/library_import.dart';

Future<XFile?> _pickList() => openFile(
  acceptedTypeGroups: const [
    XTypeGroup(
      label: 'MyAnimeList / Shikimori',
      extensions: ['xml', 'gz', 'json'],
      mimeTypes: [
        'application/xml',
        'text/xml',
        'application/json',
        'application/gzip',
        'application/x-gzip',
      ],
      uniformTypeIdentifiers: [
        'public.xml',
        'public.json',
        'org.gnu.gnu-zip-archive',
      ],
    ),
  ],
);

Future<void> showLibraryImportDialog(BuildContext context) async {
  final added = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const LibraryImportDialog(),
  );
  if (added == null || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        context.tf('Added to your library · {count}', {'count': added}),
      ),
    ),
  );
}

class LibraryImportDialog extends ConsumerStatefulWidget {
  const LibraryImportDialog({super.key, this.pickFile = _pickList});
  final Future<XFile?> Function() pickFile;

  @override
  ConsumerState<LibraryImportDialog> createState() =>
      _LibraryImportDialogState();
}

class _LibraryImportDialogState extends ConsumerState<LibraryImportDialog> {
  bool _busy = false;
  String? _error;
  LibraryImportPreview? _preview;
  String _name = '';
  int _duplicates = 0;
  int _invalid = 0;
  int _unmatched = 0;
  int _checked = 0;
  int _total = 0;
  bool _cancelled = false;

  Future<void> _choose() async {
    final repository = ref.read(canonicalLibraryRepositoryProvider);
    setState(() {
      _preview = null;
      _total = 0;
      _checked = 0;
      _busy = true;
      _error = null;
    });
    var reading = true;
    bool current() =>
        mounted &&
        !_cancelled &&
        ref.read(canonicalLibraryRepositoryProvider) == repository;
    try {
      final file = await widget.pickFile();
      if (file == null || !mounted) return;
      if (await file.length() > maxLibraryImportBytes) {
        throw const LibraryImportTooLarge();
      }
      final parsed = await compute(
        LibraryImportFile.parse,
        await file.readAsBytes(),
      );
      if (!mounted) return;
      reading = false;
      final store = ref.read(trackingSyncStoreProvider);
      if (store is MigrationSafeModeTrackingSyncStore &&
          await (store as MigrationSafeModeTrackingSyncStore)
              .isInMigrationSafeMode()) {
        throw StateError('Library is read-only');
      }
      final initial = await repository.previewLibraryImport(parsed.entries);
      if (!current()) throw StateError('Library changed');
      setState(() => _total = initial.entries.length);
      final resolved = await resolveLibraryImport(
        initial.entries,
        anilist: ref.read(anilistApiClientProvider),
        shikimori: ref.read(shikimoriClientProvider),
        isCurrent: current,
        onProgress: (count) {
          if (current()) setState(() => _checked = count);
        },
      );
      if (!current()) throw StateError('Library changed');
      final preview = await repository.previewLibraryImport(resolved);
      if (!current()) throw StateError('Library changed');
      _name = file.name;
      _preview = preview;
      _duplicates = parsed.duplicates + initial.existing + preview.existing;
      _invalid = parsed.invalid + initial.conflicts + preview.conflicts;
      _unmatched = initial.entries.length - resolved.length;
    } on LibraryImportTooLarge {
      _error =
          'Choose a smaller list. The limit is 16 MB unpacked and 20,000 entries.';
    } on Object {
      _error = reading
          ? 'No valid entries found. Choose a MyAnimeList XML or Shikimori JSON export with titles, IDs and statuses.'
          : _total > 0
          ? 'Could not check titles online. Nothing was added. Try again later.'
          : 'Could not open this library. Try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    final preview = _preview!;
    final repository = ref.read(canonicalLibraryRepositoryProvider);
    if (_busy || preview.workspaceId != repository.workspaceId) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final added = await repository.addLibraryImport(preview);
      if (mounted) Navigator.of(context).pop(added);
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Import failed. No entries were added. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final changed =
        preview != null &&
        preview.workspaceId !=
            ref.watch(canonicalLibraryRepositoryProvider).workspaceId;
    final canAdd = !changed && preview != null && preview.entries.isNotEmpty;
    final error = changed ? 'Library changed. Choose the file again.' : _error;
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Text(context.t('Import list from file')),
        content: SizedBox(
          width: 460,
          child: _busy
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: preview == null && _total > 0
                          ? _checked / _total
                          : null,
                    ),
                    const SizedBox(height: 16),
                    if (_total > 0 && preview == null)
                      Text(
                        context.tf('Checking titles · {count} / {total}', {
                          'count': _checked,
                          'total': _total,
                        }),
                      )
                    else
                      Text(
                        context.t(
                          preview == null
                              ? 'Reading list…'
                              : 'Adding to library…',
                        ),
                      ),
                  ],
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: 1 + (canAdd ? preview.entries.length : 0),
                  itemBuilder: (context, index) {
                    if (index > 0) {
                      return _ImportRow(preview!.entries[index - 1]);
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (preview == null || changed) ...[
                          Text(
                            context.t(
                              'Choose a list exported by any site as MyAnimeList (.xml, .xml.gz) or Shikimori (.json). No tracker login required.',
                            ),
                          ),
                        ] else ...[
                          Text(
                            _name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          if (canAdd)
                            Text(
                              context.tf('Anime · {anime}   Manga · {manga}', {
                                'anime': preview.entries
                                    .where(
                                      (e) =>
                                          e.mediaItem.type == MediaType.anime,
                                    )
                                    .length,
                                'manga': preview.entries
                                    .where(
                                      (e) =>
                                          e.mediaItem.type == MediaType.manga,
                                    )
                                    .length,
                              }),
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: theme.colorScheme.primary,
                              ),
                            )
                          else
                            Text(context.t('No new titles to add.')),
                          if (_duplicates > 0)
                            Text(
                              context.tf(
                                'Already saved or repeated · {count}',
                                {'count': _duplicates},
                              ),
                            ),
                          if (_unmatched > 0)
                            Text(
                              context.tf(
                                'No available catalog match · {count}',
                                {'count': _unmatched},
                              ),
                            ),
                          if (_invalid > 0)
                            Text(
                              context.tf(
                                'Invalid or conflicting entries skipped · {count}',
                                {'count': _invalid},
                              ),
                            ),
                        ],
                        if (preview == null || changed)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              context.t(
                                'MiruShin checks title IDs online with AniList and, for Shikimori lists, Shikimori. The file stays on this device.',
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        Text(
                          context.t(
                            'Only new titles are added. Existing progress stays unchanged. Your library sync settings apply.',
                          ),
                          style: theme.textTheme.bodyMedium,
                        ),
                        if (error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            context.t(error),
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ],
                        if (canAdd) const Divider(height: 24),
                      ],
                    );
                  },
                ),
        ),
        actions: _busy
            ? (preview == null && _total > 0
                  ? [
                      TextButton(
                        onPressed: () {
                          _cancelled = true;
                          Navigator.of(context).pop();
                        },
                        child: Text(context.t('Cancel')),
                      ),
                    ]
                  : null)
            : [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.t('Cancel')),
                ),
                if (canAdd)
                  FilledButton(
                    onPressed: _add,
                    child: Text(
                      context.tf('Add to Library · {count}', {
                        'count': preview.entries.length,
                      }),
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: _choose,
                    icon: const Icon(Icons.folder_open_rounded),
                    label: Text(context.t('Choose file')),
                  ),
              ],
      ),
    );
  }
}

class _ImportRow extends StatelessWidget {
  const _ImportRow(this.state);
  final UserMediaState state;

  @override
  Widget build(BuildContext context) {
    final manga = state.mediaItem.type == MediaType.manga;
    final label = switch (state.status) {
      AniListListStatus.current when manga => 'Reading',
      AniListListStatus.repeating when manga => 'Rereading',
      _ => state.status.label,
    };
    final summary = [
      context.t(label),
      [context.t(manga ? 'Chapters' : 'Episodes'), state.progress].join(' '),
      if (state.progressVolumes > 0)
        context.tf('Vol. {count}', {'count': state.progressVolumes}),
      if (state.score != null) '★ ${state.score}/10',
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(manga ? Icons.menu_book_rounded : Icons.live_tv_rounded),
      title: Text(
        state.mediaItem.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: ratingText(summary.join(' · ')),
    );
  }
}
