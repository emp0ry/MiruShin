part of '../player_page.dart';

class _SubtitleOverlay extends StatefulWidget {
  const _SubtitleOverlay({required this.state, required this.settings});
  final PlaybackState state;
  final PlayerSettings settings;

  @override
  State<_SubtitleOverlay> createState() => _SubtitleOverlayState();
}

class _SubtitleOverlayState extends State<_SubtitleOverlay> {
  @override
  void initState() {
    super.initState();
    unawaited(AppWakelock.reassert());
    widget.state.engine?.addListener(_tick);
  }

  @override
  void didUpdateWidget(covariant _SubtitleOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.engine != widget.state.engine) {
      oldWidget.state.engine?.removeListener(_tick);
      widget.state.engine?.addListener(_tick);
    }
  }

  @override
  void dispose() {
    widget.state.engine?.removeListener(_tick);
    super.dispose();
  }

  void _tick() => mounted ? setState(() {}) : null;

  @override
  Widget build(BuildContext context) {
    final PlayerEngine? controller = widget.state.engine;
    if (!widget.settings.subtitlesEnabled ||
        controller == null ||
        widget.state.subtitleCues.isEmpty) {
      return const SizedBox.shrink();
    }
    final Duration position = controller.value.position;
    final String text = widget.state.subtitleCues
        .where(
          (SubtitleCue cue) =>
              cue.contains(position, widget.settings.subtitleDelay),
        )
        .map((SubtitleCue cue) => cue.text)
        .join('\n');
    if (text.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: 24,
      right: 24,
      bottom: widget.settings.subtitleBottomOffset,
      child: IgnorePointer(
        child: AppText(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Color(widget.settings.subtitleTextColor),
            fontSize: widget.settings.subtitleFontSize,
            fontWeight: FontWeight.w700,
            shadows: widget.settings.subtitleHasBackground
                ? null
                : const <Shadow>[Shadow(offset: Offset(0, 1.5), blurRadius: 4)],
            backgroundColor: widget.settings.subtitleHasBackground
                ? Colors.black.withValues(
                    alpha: widget.settings.subtitleBackgroundOpacity,
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _PlayerErrorOverlay extends ConsumerWidget {
  const _PlayerErrorOverlay({required this.error, required this.onExit});

  final PlayerError error;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final MediaPlaybackItem? item = state.item;
    final MediaServer? server = state.server;
    final room = ref.watch(watchPartyProvider);
    final guest = room.isConnected && room.isGuest;
    final bool canTryNextServer =
        !guest && item != null && server != null && item.servers.length > 1;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ModalBarrier(
          color: Colors.black.withValues(alpha: .48),
          dismissible: false,
        ),
        SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(24),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: FocusScope(
                      autofocus: true,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.error_outline_rounded,
                            color: Theme.of(context).colorScheme.primary,
                            size: 36,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.t(error.title),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            context.t(error.message),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 12,
                            runSpacing: 12,
                            children: <Widget>[
                              TextButton.icon(
                                autofocus: !error.canRetry,
                                onPressed: onExit,
                                icon: const Icon(Icons.arrow_back_rounded),
                                label: Text(context.t('Back')),
                              ),
                              if (error.diagnostics
                                  case final String diagnostics)
                                TextButton(
                                  onPressed: () => showDialog<void>(
                                    context: context,
                                    builder: (dialog) => Consumer(
                                      builder: (context, listener, _) {
                                        listener.listen(
                                          playbackControllerProvider.select(
                                            (s) => s.error,
                                          ),
                                          (_, next) {
                                            if (!identical(next, error) &&
                                                dialog.mounted) {
                                              final route = ModalRoute.of(
                                                dialog,
                                              );
                                              if (route != null &&
                                                  route.isActive) {
                                                Navigator.of(
                                                  dialog,
                                                ).removeRoute(route);
                                              }
                                            }
                                          },
                                        );
                                        final details = [
                                          if (room.isActive && server != null)
                                            safeStreamLabel(
                                              server.name,
                                              server.voiceoverId ??
                                                  state.voiceover?.id,
                                            ),
                                          diagnostics,
                                        ].join('\n');
                                        return AlertDialog(
                                          title: Text(
                                            dialog.t('Technical details'),
                                          ),
                                          scrollable: true,
                                          content: SelectableText(details),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Clipboard.setData(
                                                    ClipboardData(
                                                      text: details,
                                                    ),
                                                  ),
                                              child: Text(
                                                dialog.t('Copy diagnostics'),
                                              ),
                                            ),
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(dialog),
                                              child: Text(dialog.t('Back')),
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                  ),
                                  child: Text(context.t('Technical details')),
                                ),
                              if (guest)
                                FilledButton.tonalIcon(
                                  onPressed: () => showPartyStreams(context),
                                  icon: const Icon(Icons.headphones_rounded),
                                  label: Text(context.t('Choose Stream')),
                                ),
                              if (canTryNextServer && server.addonMedia != null)
                                OutlinedButton.icon(
                                  icon: const Icon(
                                    Icons.play_circle_outline_rounded,
                                  ),
                                  label: Text(context.t('Choose Stream')),
                                  onPressed: () async {
                                    final picked = await chooseAddonStream(
                                      context,
                                      item.startingWith(server),
                                    );
                                    if (!context.mounted || picked == null) {
                                      return;
                                    }
                                    final current = ref.read(
                                      playbackControllerProvider,
                                    );
                                    if (!identical(item, current.item) ||
                                        !identical(error, current.error)) {
                                      return;
                                    }
                                    await ref
                                        .read(
                                          playbackControllerProvider.notifier,
                                        )
                                        .switchServer(picked.servers.first);
                                  },
                                ),
                              if (canTryNextServer)
                                FilledButton.tonalIcon(
                                  onPressed: () {
                                    final List<MediaServer> servers =
                                        item.servers;
                                    final int current = servers.indexWhere(
                                      (MediaServer s) => s.id == server.id,
                                    );
                                    final int next =
                                        (current < 0 ? 0 : current + 1) %
                                        servers.length;
                                    ref
                                        .read(
                                          playbackControllerProvider.notifier,
                                        )
                                        .switchServer(servers[next]);
                                  },
                                  icon: const Icon(Icons.dns_rounded),
                                  label: Text(context.t('Try next source')),
                                ),
                              if (error.canRetry)
                                FilledButton.icon(
                                  autofocus: true,
                                  onPressed: guest
                                      ? ref
                                            .read(watchPartyProvider.notifier)
                                            .retryHostSource
                                      : ref
                                            .read(
                                              playbackControllerProvider
                                                  .notifier,
                                            )
                                            .retry,
                                  icon: const Icon(Icons.refresh_rounded),
                                  label: Text(context.t('Retry')),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
