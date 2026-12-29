import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../addons/presentation/legacy_js_message.dart';
import '../application/watch_party_controller.dart';
import '../domain/watch_party_models.dart';

Future<void> showPartyStreams(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _PartyStreams(),
    );

class _PartyStreams extends ConsumerWidget {
  const _PartyStreams();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final room = ref.watch(watchPartyProvider);
    final controller = ref.read(watchPartyProvider.notifier);
    void select(PartyStreamChoice? choice, {bool everyone = false}) {
      Navigator.pop(context);
      controller.selectStream(choice, everyone: everyone);
    }

    return ListView(
      shrinkWrap: true,
      children: [
        ListTile(
          leading: const Icon(Icons.sync_rounded),
          title: Text(context.t('Follow host')),
          selected: room.personalStreamKey == null,
          onTap: () => select(null),
        ),
        for (final everyone in [
          false,
          if (room.permissions.canChangeStream) true,
        ]) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text(
              context.t(everyone ? 'For everyone' : 'Only for me'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          for (final choice in room.streams)
            ListTile(
              leading: Icon(
                everyone ? Icons.groups_rounded : Icons.headphones_rounded,
              ),
              selected: !everyone && room.personalStreamKey == choice.key,
              title: Text(choice.label),
              onTap: () => select(choice, everyone: everyone),
            ),
        ],
        if (room.streams.isEmpty)
          ListTile(
            title: Text(context.t('Retry')),
            onTap: () {
              Navigator.pop(context);
              controller.retryHostSource();
            },
          ),
      ],
    );
  }
}

class PartyWaitingBanner extends ConsumerWidget {
  const PartyWaitingBanner({this.inPlayer = false, super.key});
  final bool inPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final room = ref.watch(watchPartyProvider);
    final failed = inPlayer && room.isGuest && room.lastError != null;
    if (!room.isConnected || (!room.waiting && !failed)) {
      return const SizedBox.shrink();
    }
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            if (failed) ...[
              Text(legacyJsMessage(context, room.lastError!)),
              TextButton(
                onPressed: ref
                    .read(watchPartyProvider.notifier)
                    .retryHostSource,
                child: Text(context.t('Retry')),
              ),
              if (room.streams.isNotEmpty || room.personalStreamKey != null)
                TextButton(
                  onPressed: () => showPartyStreams(context),
                  child: Text(context.t('Choose Stream')),
                ),
              if (room.directPlayback != null)
                TextButton(
                  onPressed: () => context.push(AppRoutes.watchParty),
                  child: Text(context.t('Connect directly?')),
                ),
            ] else
              Text(context.t('Waiting for a participant to load…')),
            if (room.isHost)
              TextButton(
                onPressed: ref
                    .read(watchPartyProvider.notifier)
                    .continueWithoutWaiting,
                child: Text(context.t('Continue without waiting')),
              ),
          ],
        ),
      ),
    );
  }
}
