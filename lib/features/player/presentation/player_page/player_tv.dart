part of '../player_page.dart';

IconData _tvIcon(TvKind kind, {required bool connected}) => switch (kind) {
  TvKind.chromecast =>
    connected ? Icons.cast_connected_rounded : Icons.cast_rounded,
  TvKind.airPlay => Icons.airplay_rounded,
};

/// Opens the list of TVs. Lit while the video is on one of them.
class _TvButton extends ConsumerWidget {
  const _TvButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TvState tv = ref.watch(tvControllerProvider);
    if (!ref.watch(tvControllerProvider.notifier).isSupported) {
      return const SizedBox.shrink();
    }
    final TvDevice? device = tv.device;
    return IconButton(
      tooltip: context.t('Play on TV'),
      onPressed: () => unawaited(_showTvSheet(context, ref)),
      icon: Icon(
        _tvIcon(device?.kind ?? TvKind.chromecast, connected: tv.connected),
        color: device == null
            ? Colors.white
            : Theme.of(context).colorScheme.primary,
      ),
    );
  }
}

Future<void> _showTvSheet(BuildContext context, WidgetRef ref) async {
  final TvController tv = ref.read(tvControllerProvider.notifier);
  tv.clearFailure();
  tv.search();
  try {
    await _showMenuSheet(context, 'Play on TV', const <Widget>[_TvPicker()]);
  } finally {
    tv.stopSearch();
  }
}

class _TvPicker extends ConsumerWidget {
  const _TvPicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TvState tv = ref.watch(tvControllerProvider);
    final TvController controller = ref.read(tvControllerProvider.notifier);
    ref.listen<bool>(
      tvControllerProvider.select((TvState tv) => tv.connected),
      (bool? was, bool connected) {
        if (was == false && connected) Navigator.of(context).pop();
      },
    );
    final ThemeData theme = Theme.of(context);
    final TvDevice? current = tv.device;
    final Iterable<TvDevice> others = tv.devices.where(
      (TvDevice device) => device.id != current?.id,
    );
    final Widget list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (tv.failure case final RemoteFailure failure)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.error_outline_rounded,
                  color: theme.colorScheme.error,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(context.t(failure.message))),
              ],
            ),
          ),
        if (current != null) ...<Widget>[
          ListTile(
            selected: true,
            leading: Icon(_tvIcon(current.kind, connected: tv.connected)),
            title: Text(current.name),
            subtitle: Text(
              context.t(tv.connected ? 'Playing here' : 'Connecting…'),
            ),
            trailing: tv.connected
                ? TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      unawaited(
                        controller.leavesInMenu
                            ? controller.openAirPlayMenu()
                            : controller.disconnect(),
                      );
                    },
                    child: Text(context.t('Stop')),
                  )
                : const _TvSpinner(),
          ),
          if (tv.connected && controller.leavesInMenu)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                context.t('To stop, choose this device in the AirPlay menu.'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (tv.connected) const _TvVolume(),
          const Divider(),
        ],
        if (controller.hasAirPlay && current?.kind != TvKind.airPlay)
          ListTile(
            leading: const Icon(Icons.airplay_rounded),
            title: const Text('AirPlay'),
            subtitle: Text(context.t('Apple TV and TVs with AirPlay')),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).pop();
              unawaited(controller.openAirPlayMenu());
            },
          ),
        for (final TvDevice device in others)
          ListTile(
            leading: Icon(_tvIcon(device.kind, connected: false)),
            title: Text(device.name),
            subtitle: device.model.isEmpty || device.model == device.name
                ? null
                : Text(device.model),
            onTap: () => unawaited(controller.connect(device)),
          ),
        // The search goes on while the list is open.
        if (controller.hasChromecast)
          ListTile(
            leading: const _TvSpinner(),
            title: Text(context.t('Looking for Chromecast…')),
          ),
        if (!tv.searching && tv.devices.isEmpty && controller.hasChromecast)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              '${context.t('No Chromecast found. The TV has to be on the same Wi-Fi as this device.')}'
              '${controller.hasAirPlay ? ' ${context.t('Also check that MiruShin may use the local network in the system settings.')}' : ''}',
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
    // Room for a few devices from the start, so that the rows stay in place
    // while more are found.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 300),
      child: list,
    );
  }
}

class _TvSpinner extends StatelessWidget {
  const _TvSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

/// The volume of the TV itself.
class _TvVolume extends ConsumerStatefulWidget {
  const _TvVolume();

  @override
  ConsumerState<_TvVolume> createState() => _TvVolumeState();
}

class _TvVolumeState extends ConsumerState<_TvVolume> {
  double? _dragged;
  DateTime _sent = DateTime(0);

  void _send(double value, {bool last = false}) {
    final DateTime now = DateTime.now();
    // The TV answers each change, so a drag sends only a few.
    if (!last && now.difference(_sent).inMilliseconds < 150) return;
    _sent = now;
    unawaited(ref.read(playbackControllerProvider.notifier).setVolume(value));
  }

  @override
  Widget build(BuildContext context) {
    final PlayerEngine? engine = ref.watch(
      playbackControllerProvider.select((PlaybackState state) => state.engine),
    );
    if (engine is! RemotePlayerEngine || !engine.hasVolume) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<PlayerEngineState>(
      valueListenable: engine.state,
      builder: (BuildContext context, PlayerEngineState state, Widget? _) {
        final double volume = (_dragged ?? state.volume).clamp(0, 1);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: <Widget>[
              IconButton(
                tooltip: context.t(volume == 0 ? 'Unmute' : 'Mute'),
                onPressed: () => unawaited(
                  ref.read(playbackControllerProvider.notifier).toggleMute(),
                ),
                icon: Icon(
                  volume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                ),
              ),
              Expanded(
                child: Slider(
                  value: volume,
                  semanticFormatterCallback: (double value) =>
                      '${(value * 100).round()}%',
                  onChanged: (double value) {
                    setState(() => _dragged = value);
                    _send(value);
                  },
                  onChangeEnd: (double value) async {
                    _send(value, last: true);
                    // The answer of the TV takes a moment.
                    await Future<void>.delayed(const Duration(seconds: 1));
                    if (mounted) setState(() => _dragged = null);
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What this screen shows while the video is on the TV.
class _TvScreen extends ConsumerWidget {
  const _TvScreen({required this.small});

  final bool small;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final TvState tv = ref.watch(tvControllerProvider);
    final TvDevice? device = tv.device;
    if (!tv.connected || device == null) return const SizedBox.shrink();
    final MediaPlaybackItem? item = ref.watch(
      playbackControllerProvider.select((PlaybackState state) => state.item),
    );
    final String artwork = item == null
        ? ''
        : item.backdropUrl.isNotEmpty
        ? item.backdropUrl
        : item.posterUrl;
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (artwork.isNotEmpty)
            PosterImage(
              imageUrl: artwork,
              placeholder: (_, _) => const SizedBox.shrink(),
              errorWidget: (_, _, _) => const SizedBox.shrink(),
            ),
          const ColoredBox(color: Color(0xB8000000)),
          Align(
            alignment: Alignment(0, small ? 0 : -.42),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    _tvIcon(device.kind, connected: true),
                    color: Colors.white,
                    size: small ? 18 : 26,
                  ),
                  SizedBox(width: small ? 8 : 12),
                  Flexible(
                    child: Text(
                      context.tf('Playing on {device}', <String, Object>{
                        'device': device.name,
                      }),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: small ? 13 : 18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
