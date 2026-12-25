part of '../player_page.dart';

ButtonStyle _overlayActionButtonStyle() {
  return FilledButton.styleFrom(
    backgroundColor: Colors.black.withValues(alpha: .85),
    foregroundColor: Colors.white,
    side: const BorderSide(color: Colors.white24),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}

class _PlayerLoadingIndicator extends StatelessWidget {
  const _PlayerLoadingIndicator({
    this.label = 'Preparing playback…',
    this.detail,
  });
  final String? detail;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .7),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                    backgroundColor: Colors.transparent,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    detail == null
                        ? context.t(label)
                        : '${context.t(label)}\n$detail',
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TemporarySpeedBadge extends StatelessWidget {
  const _TemporarySpeedBadge({
    required this.speed,
    required this.controlsVisible,
  });

  final double speed;
  final bool controlsVisible;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: MediaQuery.paddingOf(context).top + (controlsVisible ? 64 : 22),
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.56),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                _temporarySpeedLabel(speed),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _temporarySpeedLabel(double speed) {
  final String value = speed == speed.roundToDouble()
      ? speed.toStringAsFixed(0)
      : speed
            .toStringAsFixed(2)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
  return 'x$value';
}

class _PlayerChrome extends ConsumerWidget {
  const _PlayerChrome({
    required this.isZoomed,
    required this.onToggleZoom,
    required this.isFullscreen,
    required this.isMobile,
    required this.volumeControlsEnabled,
    required this.onExit,
    required this.onToggleFullscreen,
    required this.timelineInteractions,
    required this.timelineHoverEpoch,
    required this.opening,
    this.onOpenTitle,
    this.onSelectEpisode,
    this.onEnterNativePip,
    this.tvSeedFocusNode,
  });

  final bool isZoomed;
  final VoidCallback onToggleZoom;
  final bool isFullscreen;
  final bool isMobile;
  final bool volumeControlsEnabled;
  final VoidCallback onExit;
  final VoidCallback onToggleFullscreen;
  final TimelineInteractionTracker timelineInteractions;
  final int timelineHoverEpoch;

  /// Named until its stream is there.
  final MediaPlaybackItem opening;

  /// Opens the page of what is playing. Null if it has none.
  final VoidCallback? onOpenTitle;

  /// Plays the episode the user picks from the in-player Episodes sheet.
  final void Function(String href)? onSelectEpisode;
  final VoidCallback? onEnterNativePip;

  /// On Android TV: attached to the centre play/pause button so the page can
  /// land D-pad focus there when the chrome appears.
  final FocusNode? tvSeedFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlaybackState state = ref.watch(playbackControllerProvider);
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final bool pipSupported = ref.watch(pipControllerProvider).isSupported;
    final MediaPlaybackItem? item = state.item;
    final PlayerEngine? controller = state.engine;
    final SkipMarkers markers = _effectiveSkipMarkers(
      ref.watch(skipMarkersProvider).asData?.value,
      item?.skipMarkers ?? const SkipMarkers(),
    );
    final bool seekPreviewBuffered =
        controller != null &&
        state.seekPreviewPosition != null &&
        (state.seekPreviewBufferedEnd != null ||
            _isPositionBuffered(controller, state.seekPreviewPosition!));
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    final double topScrimHeight = padding.top + 96;
    final double bottomScrimHeight = padding.bottom + 132;
    return _TvChromeFocusTheme(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topScrimHeight,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[Colors.black87, Colors.transparent],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: bottomScrimHeight,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: <Color>[Colors.black87, Colors.transparent],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        tooltip: context.t('Back'),
                        onPressed: onExit,
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: _TitleButton(
                          item: item ?? opening,
                          onPressed: onOpenTitle,
                        ),
                      ),
                      if (MediaQuery.sizeOf(context).width >= 480) ...<Widget>[
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * .23,
                          ),
                          child: _TopChip(
                            label: state.server == null
                                ? context.t('Server')
                                : context.l10n.numbered(state.server!.name),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * .12,
                          ),
                          child: _TopChip(
                            label: state.quality?.isAuto != false
                                ? context.t('Auto')
                                : state.quality!.label,
                          ),
                        ),
                      ],
                      if (onEnterNativePip != null)
                        IconButton(
                          tooltip: 'Picture in Picture',
                          onPressed: onEnterNativePip,
                          icon: const Icon(
                            Icons.picture_in_picture_alt_rounded,
                            color: Colors.white,
                          ),
                        )
                      else if (pipSupported &&
                          state.engine is! RemotePlayerEngine)
                        IconButton(
                          onPressed: () {
                            final double rawAr =
                                controller?.value.aspectRatio ?? 0;
                            final double ar = rawAr > 0 ? rawAr : 16 / 9;
                            final bool playing =
                                controller?.value.isPlaying ?? true;
                            unawaited(
                              ref
                                  .read(pipControllerProvider)
                                  .enter(
                                    aspectRatio: ar,
                                    isPlaying: playing,
                                    hasNext: true,
                                  ),
                            );
                          },
                          icon: const Icon(
                            Icons.picture_in_picture_alt_rounded,
                            color: Colors.white,
                          ),
                        ),
                      const _TvButton(),
                      _WatchPartyButton(party: ref.watch(watchPartyProvider)),
                      IconButton(
                        tooltip: context.t('Settings'),
                        onPressed: () => _showSettings(
                          context,
                          ref,
                          volumeControlsEnabled: volumeControlsEnabled,
                        ),
                        icon: const Icon(
                          Icons.settings_rounded,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                // Listen to the engine state directly so the buffering spinner
                // clears the moment playback resumes. Reading controller.value
                // only on Riverpod rebuilds left a stale spinner spinning over a
                // stream that was already playing until the user toggled
                // play/pause or fullscreen.
                if (controller == null)
                  _PlayerLoadingIndicator(
                    label: switch (state.phase) {
                      PlaybackPhase.preparing =>
                        state.server?.addonMedia != null
                            ? 'Resolving source…'
                            : 'Preparing playback…',
                      PlaybackPhase.connectingTorrent =>
                        state.torrentProgress?.stage ??
                            'Connecting to peers and checking media…',
                      PlaybackPhase.startingDecoder =>
                        ref.watch(
                              tvControllerProvider.select((tv) => tv.connected),
                            )
                            ? 'Opening on TV…'
                            : 'Starting decoder…',
                      PlaybackPhase.recovering => 'Recovering playback…',
                    },
                    detail: switch (state.torrentProgress) {
                      final sample?
                          when state.phase == PlaybackPhase.connectingTorrent =>
                        '${context.tf('Peers: {count}', {'count': sample.peers})} · ${(sample.bytesPerSecond / 1024).toStringAsFixed(1)} KiB/s · ${sample.seconds}s'
                            '${sample.piecePercent == null ? "" : " · ${sample.piecePercent}%"}',
                      _ => null,
                    },
                  )
                else
                  ValueListenableBuilder<PlayerEngineState>(
                    valueListenable: controller.state,
                    builder:
                        (
                          BuildContext context,
                          PlayerEngineState engineState,
                          Widget? _,
                        ) {
                          final bool opening =
                              state.loading &&
                              !engineState.isInitialized &&
                              !engineState.isPlaying;
                          final bool resuming =
                              state.desiredPlaying && state.resumeStabilizing;
                          final bool showLoading =
                              opening ||
                              !engineState.isInitialized ||
                              resuming ||
                              (state.desiredPlaying &&
                                  engineState.isBuffering &&
                                  !seekPreviewBuffered);
                          if (showLoading) {
                            return _PlayerLoadingIndicator(
                              label: resuming
                                  ? 'Resuming playback…'
                                  : !engineState.isInitialized
                                  ? 'Starting decoder…'
                                  : 'Buffering…',
                            );
                          }
                          if (isMobile) {
                            return _CenterPlayPauseButton(
                              controller: controller,
                              focusNode: tvSeedFocusNode,
                            );
                          }
                          return const SizedBox.shrink();
                        },
                  ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Column(
                    children: <Widget>[
                      if (controller != null)
                        _PositionBar(
                          controller: controller,
                          skipMarkers: markers,
                          interactions: timelineInteractions,
                          hoverRegionKey: ValueKey<int>(timelineHoverEpoch),
                        ),
                      const SizedBox(height: 8),
                      Row(
                        children: <Widget>[
                          _BottomLeftControls(
                            controller: controller,
                            isMobile: isMobile,
                            volumeControlsEnabled: volumeControlsEnabled,
                          ),
                          const SizedBox(width: 18),
                          Expanded(
                            child: LayoutBuilder(
                              builder:
                                  (
                                    BuildContext context,
                                    BoxConstraints constraints,
                                  ) {
                                    final double width = constraints.maxWidth;
                                    final bool compactStreams = width < 650;
                                    final bool compactEpisodes = width < 585;
                                    final bool compactSubs = width < 505;
                                    final bool compactZoom = width < 460;
                                    final bool compactSpeed = width < 390;
                                    final bool compactQuality = width < 340;
                                    Widget speedButton(double speed) {
                                      final String label =
                                          '${speed.toStringAsFixed(speed == speed.roundToDouble() ? 0 : 2)}x';
                                      return _ChromeButton(
                                        icon: Icons.speed_rounded,
                                        label: label,
                                        showLabel: !compactSpeed,
                                        onTap: () =>
                                            _showSpeedMenu(context, ref),
                                      );
                                    }

                                    return Align(
                                      alignment: Alignment.centerRight,
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        reverse: true,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            _ChromeButton(
                                              icon: Icons.dns_rounded,
                                              label: 'Streams',
                                              showLabel: !compactStreams,
                                              onTap: () => _showStreamsMenu(
                                                context,
                                                ref,
                                              ),
                                            ),
                                            if (item != null &&
                                                item.seasons.isNotEmpty)
                                              _ChromeButton(
                                                icon:
                                                    Icons.video_library_rounded,
                                                label: 'Episodes',
                                                showLabel: !compactEpisodes,
                                                onTap: () => _showEpisodes(
                                                  context,
                                                  item,
                                                  onSelect: onSelectEpisode,
                                                ),
                                              ),
                                            _ChromeButton(
                                              icon: Icons.subtitles_rounded,
                                              label: 'Subs',
                                              showLabel: !compactSubs,
                                              onTap: () => _showSubtitleMenu(
                                                context,
                                                ref,
                                              ),
                                            ),
                                            if (controller
                                                is! RemotePlayerEngine)
                                              _ChromeButton(
                                                icon: isZoomed
                                                    ? Icons
                                                          .fullscreen_exit_rounded
                                                    : Icons
                                                          .zoom_out_map_rounded,
                                                label: isZoomed
                                                    ? 'Normal'
                                                    : 'Zoom',
                                                showLabel: !compactZoom,
                                                onTap: onToggleZoom,
                                              ),
                                            if (controller == null)
                                              speedButton(
                                                displayedPlaybackSpeed(
                                                  state,
                                                  settings,
                                                ),
                                              )
                                            else
                                              ValueListenableBuilder<
                                                PlayerEngineState
                                              >(
                                                valueListenable:
                                                    controller.state,
                                                builder:
                                                    (
                                                      BuildContext context,
                                                      PlayerEngineState value,
                                                      Widget? child,
                                                    ) => speedButton(
                                                      value.playbackSpeed,
                                                    ),
                                              ),
                                            _ChromeButton(
                                              icon: Icons.high_quality_rounded,
                                              label: context.t('Quality'),
                                              showLabel: !compactQuality,
                                              onTap: () => _showQualityMenu(
                                                context,
                                                ref,
                                              ),
                                            ),
                                            if (kIsWeb || !isMobile)
                                              _ChromeIconButton(
                                                icon: isFullscreen
                                                    ? Icons
                                                          .fullscreen_exit_rounded
                                                    : Icons.fullscreen_rounded,
                                                tooltip: context.t(
                                                  isFullscreen
                                                      ? 'Exit fullscreen'
                                                      : 'Fullscreen',
                                                ),
                                                onTap: onToggleFullscreen,
                                              ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// What is playing. Leads to the page of the title if there is one.
class _TitleButton extends StatelessWidget {
  const _TitleButton({required this.item, required this.onPressed});

  final MediaPlaybackItem item;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final Widget label = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: AppText(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0,
                    height: 1.2,
                  ),
                ),
              ),
              if (onPressed != null)
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: Colors.white70,
                ),
            ],
          ),
          if (item.mediaType != MediaType.movie || item.subtitle.isNotEmpty)
            Text(
              _episodeLabel(context, item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white.withValues(alpha: .72)),
            ),
        ],
      ),
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: onPressed == null
          ? label
          : Tooltip(
              message: context.t('Open title'),
              child: Semantics(
                button: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    hoverColor: Colors.white12,
                    onTap: onPressed,
                    child: label,
                  ),
                ),
              ),
            ),
    );
  }
}

/// On Android TV, gives every chrome button a clearly visible focus state
/// (accent ring + fill) so the D-pad position is readable from the couch.
/// Everywhere else it is a no-op.
class _TvChromeFocusTheme extends StatelessWidget {
  const _TvChromeFocusTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!TvPlatform.isAndroidTv) return child;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ButtonStyle style = ButtonStyle(
      overlayColor: WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) => states.contains(WidgetState.focused)
            ? scheme.primary.withValues(alpha: 0.45)
            : null,
      ),
      side: WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) => states.contains(WidgetState.focused)
            ? BorderSide(color: scheme.primary, width: 2.5)
            : null,
      ),
    );
    return IconButtonTheme(
      data: IconButtonThemeData(style: style),
      child: TextButtonTheme(
        data: TextButtonThemeData(style: style),
        child: FilledButtonTheme(
          data: FilledButtonThemeData(style: style),
          child: child,
        ),
      ),
    );
  }
}

String _episodeLabel(BuildContext context, MediaPlaybackItem item) {
  final ep = item.episodeNumber;
  final String title = item.id.contains(':trailer:')
      ? context.t(item.subtitle)
      : context.l10n.numbered(item.subtitle);
  if (item.mediaType == MediaType.movie || ep <= 0 || !ep.isFinite) {
    return title;
  }
  final number = ep == ep.truncateToDouble()
      ? ep.toInt().toString()
      : ep.toString();
  final prefix = "${context.t('Episode')} $number";
  if (title.isEmpty || title == prefix) return prefix;
  return '$prefix · $title';
}

class _ChromeButton extends StatelessWidget {
  const _ChromeButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.showLabel = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    if (!showLabel) {
      return IconButton(
        tooltip: context.t(label),
        onPressed: onTap,
        color: Colors.white,
        icon: Icon(icon),
      );
    }

    return TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, color: Colors.white),
      label: Text(
        context.t(label),
        style: const TextStyle(color: Colors.white),
      ),
    );
  }
}

/// Top-bar action that opens the watch-party hub. Tinted when a party is active
/// so the host/guest can see at a glance that sync is on.
class _WatchPartyButton extends StatelessWidget {
  const _WatchPartyButton({required this.party});

  final WatchPartyRoomState party;

  @override
  Widget build(BuildContext context) {
    final bool active = party.isActive;
    final Color color = active
        ? Theme.of(context).colorScheme.primary
        : Colors.white;
    return IconButton(
      tooltip: party.isGuest
          ? context.t('Watch party (guest)')
          : active
          ? context.t('Watch party (host)')
          : context.t('Watch with Friend'),
      onPressed: () => context.push(AppRoutes.watchParty),
      icon: Icon(
        active ? Icons.group_rounded : Icons.group_add_outlined,
        color: color,
      ),
    );
  }
}

class _ChromeIconButton extends StatelessWidget {
  const _ChromeIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: context.t(tooltip),
      onPressed: onTap,
      color: Colors.white,
      icon: Icon(icon),
    );
  }
}

class _TopChip extends StatelessWidget {
  const _TopChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: AppText(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
