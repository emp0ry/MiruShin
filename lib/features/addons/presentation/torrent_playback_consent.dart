import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../application/universal_addons.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';

Future<TorrentCompanion?> authorizeTorrentPlayback(
  BuildContext context,
  WidgetRef ref,
) async {
  final engine = ref.read(managedTorrentEngineProvider);
  final external = await ref.read(addonTorrentCompanionProvider.future);
  if (!context.mounted) return null;
  if (external == null && !engine.available) {
    throw const AddonException(
      'Automatic torrent playback is unavailable in this build.',
    );
  }
  final allowed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.t('Torrent playback')),
      content: Text(
        context.t(
          'MiruShin connects to torrent trackers and peers to stream this video. Peers can see your IP address, and playback uses upload and download data.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.t('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(context.t('Play torrent')),
        ),
      ],
    ),
  );
  if (allowed != true || !context.mounted) return null;
  return external ?? await engine.start();
}
