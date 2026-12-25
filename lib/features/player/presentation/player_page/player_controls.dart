part of '../player_page.dart';

class _PositionLabel extends ConsumerStatefulWidget {
  const _PositionLabel({required this.controller, this.style});

  final PlayerEngine? controller;
  final TextStyle? style;

  @override
  ConsumerState<_PositionLabel> createState() => _PositionLabelState();
}

class _PositionLabelState extends ConsumerState<_PositionLabel> {
  @override
  void initState() {
    super.initState();
    unawaited(AppWakelock.reassert());
    widget.controller?.addListener(_tick);
  }

  @override
  void didUpdateWidget(covariant _PositionLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_tick);
      widget.controller?.addListener(_tick);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      _label(widget.controller),
      style: (widget.style ?? const TextStyle(color: Colors.white70)).copyWith(
        fontFamily: AppFonts.mono,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  String _label(PlayerEngine? controller) {
    if (controller == null || !controller.value.isInitialized) {
      return '00:00 / 00:00';
    }
    // The bottom-left time label always shows the real playback position.
    // Hover/drag seek preview time is displayed only inside the preview bubble.
    final Duration shownPosition = controller.value.position;
    return '${_fmt(shownPosition)} / ${_fmt(controller.value.duration)}';
  }

  String _fmt(Duration d) {
    final int h = d.inHours;
    final int m = d.inMinutes.remainder(60);
    final int s = d.inSeconds.remainder(60);
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

(bool, bool) _playPauseState(WidgetRef ref, PlayerEngine? controller) {
  final playback = ref.watch(playbackControllerProvider);
  final ready = controller?.value.isInitialized == true;
  final native = controller?.value.isPlaying == true;
  if (playback.engine != controller) return (ready, native);
  final room = ref.watch(watchPartyProvider);
  if (room.isConnected) {
    final allowed =
        room.isHost ||
        room.permissions.canControlPlayback ||
        ref.read(playbackControllerProvider.notifier).needsGuestTap;
    return (ready && allowed, playback.desiredPlaying);
  }
  final useIntent =
      !kIsWeb ||
      playback.playPauseOperationInFlight ||
      playback.resumeStabilizing;
  return (ready, native || (useIntent && playback.desiredPlaying));
}

class _CenterPlayPauseButton extends ConsumerWidget {
  const _CenterPlayPauseButton({required this.controller, this.focusNode});

  final PlayerEngine? controller;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (enabled, playing) = _playPauseState(ref, controller);
    return IconButton(
      tooltip: playing ? 'Pause' : 'Play',
      iconSize: 56,
      padding: EdgeInsets.zero,
      color: Colors.white,
      disabledColor: Colors.white38,
      focusNode: focusNode,
      onPressed: enabled
          ? ref.read(playbackControllerProvider.notifier).togglePlay
          : null,
      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
    );
  }
}

class _BottomLeftControls extends StatelessWidget {
  const _BottomLeftControls({
    required this.controller,
    required this.volumeControlsEnabled,
    this.isMobile = false,
  });

  final PlayerEngine? controller;
  final bool isMobile;
  final bool volumeControlsEnabled;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!isMobile) _PlayPauseButton(controller: controller),
        if (!isMobile) const SizedBox(width: 8),
        if (volumeControlsEnabled) _InlineVolumeControl(controller: controller),
        if (volumeControlsEnabled) const SizedBox(width: 10),
        _PositionLabel(
          controller: controller,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0,
          ),
        ),
      ],
    );
  }
}

class _PlayPauseButton extends ConsumerStatefulWidget {
  const _PlayPauseButton({required this.controller});

  final PlayerEngine? controller;

  @override
  ConsumerState<_PlayPauseButton> createState() => _PlayPauseButtonState();
}

class _PlayPauseButtonState extends ConsumerState<_PlayPauseButton> {
  @override
  void initState() {
    super.initState();
    unawaited(AppWakelock.reassert());
    widget.controller?.addListener(_tick);
  }

  @override
  void didUpdateWidget(covariant _PlayPauseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_tick);
      widget.controller?.addListener(_tick);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final PlayerEngine? controller = widget.controller;
    final (enabled, playing) = _playPauseState(ref, controller);
    return IconButton(
      tooltip: playing ? 'Pause' : 'Play',
      iconSize: 24,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 32, height: 36),
      color: Colors.white,
      disabledColor: Colors.white38,
      onPressed: enabled
          ? ref.read(playbackControllerProvider.notifier).togglePlay
          : null,
      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
    );
  }
}

class _InlineVolumeControl extends ConsumerStatefulWidget {
  const _InlineVolumeControl({required this.controller});

  final PlayerEngine? controller;

  @override
  ConsumerState<_InlineVolumeControl> createState() =>
      _InlineVolumeControlState();
}

class _InlineVolumeControlState extends ConsumerState<_InlineVolumeControl> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final PlayerEngine? controller =
        ref.watch(playbackControllerProvider).engine ?? widget.controller;
    final double volume = (controller?.value.volume ?? 1).clamp(0, 1);
    final IconData icon = volume <= 0
        ? Icons.volume_off_rounded
        : volume < 0.5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            tooltip: 'Volume',
            iconSize: 24,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 32, height: 36),
            color: Colors.white,
            onPressed: () =>
                ref.read(playbackControllerProvider.notifier).toggleMute(),
            icon: Icon(icon),
          ),
          // While collapsed (width 0) the slider is invisible but would still
          // be focusable. On TV, that makes the D-pad vanish into it while the
          // slider then eats all four arrow keys. Keep it out of focus until
          // it is actually shown.
          ExcludeFocus(
            excluding: !_hovered,
            child: ClipRect(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: _hovered ? 96 : 0,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: _hovered ? 1 : 0,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, right: 8),
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        activeTrackColor: Colors.white,
                        inactiveTrackColor: Colors.white.withValues(
                          alpha: 0.35,
                        ),
                        thumbColor: Colors.white,
                        overlayColor: Colors.white.withValues(alpha: 0.12),
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 10,
                        ),
                      ),
                      child: Slider(
                        value: volume,
                        onChanged: (double next) => ref
                            .read(playbackControllerProvider.notifier)
                            .setVolume(next),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
