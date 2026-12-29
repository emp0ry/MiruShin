import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../addons/application/legacy_addon_access.dart';
import '../../addons/application/legacy_js_addons_provider.dart';
import '../../addons/data/legacy_js_bridge.dart';
import '../../addons/domain/legacy_js_models.dart';
import '../../addons/presentation/legacy_js_message.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../../watch/presentation/direct_playback_dialog.dart';
import '../application/watch_party_controller.dart';
import '../domain/watch_party_models.dart';
import 'party_playback_controls.dart';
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
                ? SingleChildScrollView(child: _ActivePartyCard(party: party))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Icon(
                        Icons.groups_rounded,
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
                        onPressed: () {
                          ref.read(watchPartyProvider.notifier).createRoom();
                          context.push(AppRoutes.watchPartyCreate);
                        },
                        icon: const Icon(Icons.add_rounded),
                        label: Text(context.t('Create a room')),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => context.push(AppRoutes.watchPartyJoin),
                        icon: const Icon(Icons.login_rounded),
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

class _ActivePartyCard extends ConsumerStatefulWidget {
  const _ActivePartyCard({required this.party});

  final WatchPartyRoomState party;

  @override
  ConsumerState<_ActivePartyCard> createState() => _ActivePartyCardState();
}

class _ActivePartyCardState extends ConsumerState<_ActivePartyCard> {
  WatchPartyDirectPlaybackOffer? _shown;

  Future<void> _offerDirectPlayback(WatchPartyDirectPlaybackOffer offer) async {
    bool current() {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
        return false;
      }
      final room = ref.read(watchPartyProvider);
      return room.isGuest &&
          room.isConnected &&
          room.directPlayback == offer &&
          ref.read(legacyJsAddonsProvider).byId(offer.addon.id) ==
              offer.addon &&
          offer.addon.enabled &&
          ref.read(legacyAddonAccessProvider).value?.allows(offer.addon.id) ==
              true &&
          ref.read(metadataContentPolicyProvider).allowsSources(offer.media);
    }

    if (!current()) return;
    final permission = await showDirectPlaybackDialog(
      context,
      addon: offer.addon.manifest.sourceName,
      host: offer.host,
    );
    if (permission == null || !current()) return;
    try {
      final ok = await legacyJsRequest('allowDirect', {
        'id': offer.addon.id,
        'host': offer.host,
        'remember': permission == DirectPlaybackPermission.always,
      });
      if (ok == true && current()) {
        ref.read(watchPartyProvider.notifier).retryHostSource();
      }
    } on LegacyJsAddonException catch (error) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(legacyJsMessage(context, error.message))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final party = widget.party;
    final offer = party.directPlayback;
    final canOffer =
        offer != null &&
        party.isGuest &&
        party.isConnected &&
        offer.addon.enabled &&
        ref.watch(legacyJsAddonsProvider).byId(offer.addon.id) == offer.addon &&
        ref.watch(legacyAddonAccessProvider).value?.allows(offer.addon.id) ==
            true &&
        ref.watch(metadataContentPolicyProvider).allowsSources(offer.media);
    if (canOffer &&
        _shown != offer &&
        ModalRoute.isCurrentOf(context) == true) {
      _shown = offer;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _offerDirectPlayback(offer),
      );
    }
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Icon(
          party.isHost ? Icons.cast_connected_rounded : Icons.group_rounded,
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
        const PartyWaitingBanner(),
        if (party.isGuest &&
            party.isConnected &&
            (party.streams.isNotEmpty || party.personalStreamKey != null))
          TextButton.icon(
            onPressed: () => showPartyStreams(context),
            icon: const Icon(Icons.headphones_rounded),
            label: Text(context.t('Streams')),
          ),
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
              legacyJsMessage(context, party.lastError!),
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.onErrorContainer),
            ),
          ),
          const SizedBox(height: 8),
          if (canOffer)
            FilledButton(
              onPressed: () => _offerDirectPlayback(offer),
              child: Text(context.t('Connect directly?')),
            ),
          OutlinedButton.icon(
            onPressed: () =>
                ref.read(watchPartyProvider.notifier).retryHostSource(),
            icon: const Icon(Icons.refresh_rounded),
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
          icon: const Icon(Icons.logout_rounded),
          label: Text(context.t('Leave party')),
        ),
      ],
    );
  }
}
