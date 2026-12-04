import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/icons/mingcute_icons.dart';
import '../../../core/widgets/app_text.dart';
import '../domain/watch_party_models.dart';

/// A compact, colour-coded line describing the current connection status.
class WatchPartyStatusText extends StatelessWidget {
  const WatchPartyStatusText({super.key, required this.party});

  final WatchPartyRoomState party;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final (String label, Color color) = switch (party.status) {
      WatchPartyConnectionStatus.idle => (
        context.t('Not connected'),
        colors.onSurfaceVariant,
      ),
      WatchPartyConnectionStatus.signaling => (
        context.t('Waiting for the other device…'),
        colors.onSurfaceVariant,
      ),
      WatchPartyConnectionStatus.connecting => (
        context.t('Connecting…'),
        colors.onSurfaceVariant,
      ),
      WatchPartyConnectionStatus.connected => (
        context.t('Connected'),
        colors.primary,
      ),
      WatchPartyConnectionStatus.reconnecting => (
        context.t('Reconnecting…'),
        colors.tertiary,
      ),
      WatchPartyConnectionStatus.closed => (
        context.t('Disconnected'),
        colors.error,
      ),
      WatchPartyConnectionStatus.error => (
        context.t(party.lastError ?? 'Something went wrong'),
        colors.error,
      ),
    };

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (party.status == WatchPartyConnectionStatus.signaling ||
            party.status == WatchPartyConnectionStatus.connecting ||
            party.status == WatchPartyConnectionStatus.reconnecting)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Icon(
              party.status == WatchPartyConnectionStatus.connected
                  ? MingCuteIcons.checkCircle
                  : MingCuteIcons.information,
              size: 16,
              color: color,
            ),
          ),
        Flexible(
          child: AppText(
            label,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}
