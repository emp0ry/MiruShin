import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/application/tracker_sync_coordinator.dart';
import '../../tracking/domain/tracker_models.dart';
import '../application/canonical_library_repository.dart';
import '../domain/canonical_library_models.dart';

final _progressSync = StreamProvider.autoDispose
    .family<
      ({bool pending, bool blocked, CanonicalLibraryConflict? conflict}),
      String
    >(
      (ref, mediaId) => ref
          .watch(canonicalLibraryRepositoryProvider)
          .watchAniListProgressSync(mediaId),
    );

class AniListProgressSyncNotice extends ConsumerStatefulWidget {
  const AniListProgressSyncNotice({required this.mediaId, super.key});

  final String mediaId;

  @override
  ConsumerState<AniListProgressSyncNotice> createState() =>
      _AniListProgressSyncNoticeState();
}

class _AniListProgressSyncNoticeState
    extends ConsumerState<AniListProgressSyncNotice> {
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(_progressSync(widget.mediaId)).value;
    if (sync == null || (!sync.pending && sync.conflict == null)) {
      return const SizedBox.shrink();
    }
    final conflict = sync.conflict;
    final connected = ref.watch(
      settingsProvider.select((settings) => settings.hasAniListSession),
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: conflict == null
          ? Text(
              context.t(
                sync.blocked
                    ? 'AniList could not save this episode progress. Check the count and try again.'
                    : connected
                    ? 'Episode progress is waiting to sync with AniList.'
                    : 'Reconnect AniList to sync episode progress.',
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.t('Choose which episode progress to keep.')),
                Wrap(
                  spacing: AppSpacing.sm,
                  children: [
                    OutlinedButton(
                      onPressed: _saving
                          ? null
                          : () => _resolve(conflict, false),
                      child: Text(
                        _label('Keep MiruShin progress', conflict.localValue),
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _saving
                          ? null
                          : () => _resolve(conflict, true),
                      child: Text(
                        _label('Use AniList progress', conflict.incomingValue),
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  String _label(String label, Object? data) {
    if (data is! Map) return context.t(label);
    final progress = data['progress'];
    return progress is num
        ? '${context.t(label)} (${progress.toInt()})'
        : context.t(label);
  }

  Future<void> _resolve(
    CanonicalLibraryConflict conflict,
    bool useAniList,
  ) async {
    setState(() => _saving = true);
    final repository = ref.read(canonicalLibraryRepositoryProvider);
    final coordinator = ref.read(trackerSyncCoordinatorProvider);
    final settings = ref.read(settingsProvider);
    try {
      await repository.resolveConflict(
        conflictId: conflict.conflictId,
        takeIncoming: useAniList,
        trackerTargets: {
          if (settings.hasAniListSession ||
              settings.selectedLibraryAniListId != null)
            TrackerSource.anilist,
          if (settings.hasMalSession) TrackerSource.mal,
          if (settings.hasShikimoriSession) TrackerSource.shikimori,
        },
      );
      coordinator.requestDelivery();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t('Could not save your choice. Please try again.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
