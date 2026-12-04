import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../core/icons/mingcute_icons.dart';
import '../application/watch_party_controller.dart';
import '../domain/watch_party_models.dart';
import 'watch_party_permission_controls.dart';
import 'watch_party_status_text.dart';

/// Hub for the watch-party feature: start a room as host, join one as guest, or
/// view/leave the currently active party.
class WatchPartyScreen extends ConsumerWidget {
  const WatchPartyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final WatchPartyRoomState party = ref.watch(watchPartyProvider);
    final ColorScheme colors = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          key: const ValueKey<String>('watch-party-back'),
          onPressed: () => goBackOrGo(context, AppRoutes.board),
        ),
        title: Text(context.t('Watch with Friends')),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: party.isActive
                ? _ActivePartyCard(party: party)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Icon(
                        MingCuteIcons.group,
                        size: 64,
                        color: colors.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        context.t('Watch the same episode together, in sync.'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.t(
                          'Each device plays its own local stream. Only playback control is shared. The host controls play, pause, seek, speed and the episode/source.',
                        ),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 28),
                      FilledButton.icon(
                        onPressed: () =>
                            context.push(AppRoutes.watchPartyCreate),
                        icon: const Icon(MingCuteIcons.add),
                        label: Text(context.t('Create a room')),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => context.push(AppRoutes.watchPartyJoin),
                        icon: const Icon(MingCuteIcons.enterDoor),
                        label: Text(context.t('Join a room')),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _ActivePartyCard extends ConsumerWidget {
  const _ActivePartyCard({required this.party});

  final WatchPartyRoomState party;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Icon(
          party.isHost ? MingCuteIcons.cast : MingCuteIcons.group,
          size: 56,
          color: colors.primary,
        ),
        const SizedBox(height: 16),
        Text(
          party.isHost
              ? context.t('You are the host')
              : context.t('You joined as a guest'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (party.roomCode != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            '${context.t('Room')} ${party.roomCode}',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              letterSpacing: 2,
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        WatchPartyStatusText(party: party),
        if (party.isGuest &&
            party.isConnected &&
            party.lastError?.trim().isNotEmpty == true) ...<Widget>[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              context.t(party.lastError!),
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onErrorContainer),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () =>
                ref.read(watchPartyProvider.notifier).retryHostSource(),
            icon: const Icon(MingCuteIcons.refreshAnticlockwise1),
            label: Text(context.t('Retry')),
          ),
        ],
        if (party.connectionMode ==
            WatchPartyConnectionMode.selfHostedRelay) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            '${party.participants.where((WatchPartyParticipant participant) => participant.connected).length} ${context.t('participants connected')}',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (!party.hostConnected) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              context.t('Host disconnected. Waiting for reconnection…'),
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.tertiary),
            ),
          ],
        ],
        const SizedBox(height: 20),
        WatchPartyPermissionControls(party: party),
        const SizedBox(height: 28),
        OutlinedButton.icon(
          onPressed: () => ref.read(watchPartyProvider.notifier).leave(),
          icon: const Icon(MingCuteIcons.exitDoor),
          label: Text(context.t('Leave party')),
        ),
      ],
    );
  }
}
