import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization/app_localizations.dart';
import '../../core/widgets/compact_switch.dart';
import '../../shared/models/media_item.dart';
import '../player/application/player_settings.dart';
import '../tracking/application/tracker_sync_coordinator.dart';
import '../tracking/domain/tracking_sync_models.dart';
import 'reader_repository.dart';

const autoProgressDescription =
    'At 85%, mark an episode watched or a chapter read and sync with connected trackers.';

/// Only the app's selected manga supplies tracker IDs. Addons supply a
/// chapter number, never the account or the identity used to write progress.
({bool enabled, Future<bool> Function(bool) finish})? readerTracking(
  WidgetRef ref,
  MediaItem? media,
  int? chapter,
) {
  if (media == null ||
      media.type != MediaType.manga ||
      chapter == null ||
      chapter < 1 ||
      !MediaIdentity.fromExternalIds(
        media.externalIds,
        mediaId: media.id,
      ).hasProviderId) {
    return null;
  }
  final repository = ref.watch(readerRepositoryProvider);
  final enabled =
      ref.watch(playerSettingsProvider).asData?.value.autoAnilistSync == true;
  final context = ref.context;
  Future<bool> finish(bool automatic) async {
    // The page checkpoint ahead of this callback may outlive the route.
    if (!context.mounted ||
        !identical(repository, ref.read(readerRepositoryProvider)) ||
        (automatic &&
            ref.read(playerSettingsProvider).asData?.value.autoAnilistSync !=
                true)) {
      return false;
    }
    final saved = await ref
        .read(trackerSyncCoordinatorProvider)
        .markAddonChapterRead(media, chapter);
    if (!automatic && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            context.t(
              saved
                  ? 'Chapter marked read.'
                  : 'Progress unchanged. Only the next numbered chapter can advance your list.',
            ),
          ),
        ),
      );
    }
    return saved;
  }

  return (enabled: enabled, finish: finish);
}

class ReaderAutoProgressSwitch extends ConsumerWidget {
  const ReaderAutoProgressSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(playerSettingsProvider).asData?.value;
    return CompactSwitchTile(
      secondary: const Icon(Icons.sync_rounded),
      title: Text(context.t('Auto Progress')),
      subtitle: Text(context.t(autoProgressDescription)),
      value: settings?.autoAnilistSync ?? false,
      onChanged: settings == null
          ? null
          : ref.read(playerSettingsProvider.notifier).setAutoAnilistSync,
    );
  }
}
