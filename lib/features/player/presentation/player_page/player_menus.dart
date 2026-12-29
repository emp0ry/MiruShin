part of '../player_page.dart';

class _MenuSectionHeader extends StatelessWidget {
  const _MenuSectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        context.t(label),
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w800,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

Future<void> _showStreamsMenu(BuildContext context, WidgetRef ref) async {
  final room = ref.read(watchPartyProvider);
  if (room.isConnected && room.isGuest) {
    return showPartyStreams(context);
  }
  final NavigatorState navigator = Navigator.of(context);
  final PlaybackState state = ref.read(playbackControllerProvider);
  final List<MediaServer> servers =
      state.item?.servers ?? const <MediaServer>[];
  final List<VoiceOverTrack> voiceovers =
      state.server?.voiceovers ?? const <VoiceOverTrack>[];
  final host =
      room.isHost &&
      (room.isConnected ||
          room.status == WatchPartyConnectionStatus.reconnecting);
  final playback = ref.read(playbackControllerProvider.notifier);
  await _showMenuSheet(context, 'Streams', <Widget>[
    for (final localOnly in <bool>[if (host) true, false]) ...<Widget>[
      if (host)
        _MenuSectionHeader(localOnly ? 'Only for me' : 'For everyone')
      else
        const _MenuSectionHeader('Servers'),
      for (final MediaServer server in servers)
        ListTile(
          selected: (!host || localOnly) && server.id == state.server?.id,
          leading: const Icon(Icons.dns_rounded),
          title: Text(server.name),
          trailing: host
              ? Icon(
                  localOnly ? Icons.headphones_rounded : Icons.groups_rounded,
                )
              : null,
          subtitle: Text(server.sourceName),
          onTap: () {
            navigator.pop();
            playback.switchServer(server, localOnly: localOnly);
          },
        ),
      if (voiceovers.isNotEmpty) ...<Widget>[
        if (!host) const _MenuSectionHeader('Voiceovers'),
        for (final VoiceOverTrack track in voiceovers)
          ListTile(
            selected: (!host || localOnly) && track.id == state.voiceover?.id,
            leading: const Icon(Icons.record_voice_over_rounded),
            title: Text(track.label),
            trailing: host
                ? Icon(
                    localOnly ? Icons.headphones_rounded : Icons.groups_rounded,
                  )
                : null,
            onTap: () {
              navigator.pop();
              playback.switchVoiceover(track, localOnly: localOnly);
            },
          ),
      ],
    ],
  ]);
}

Future<void> _showQualityMenu(BuildContext context, WidgetRef ref) async {
  final NavigatorState navigator = Navigator.of(context);
  final PlaybackState state = ref.read(playbackControllerProvider);
  final List<StreamQuality> qualities =
      state.server?.qualities.isNotEmpty == true
      ? state.server!.qualities
      : <StreamQuality>[StreamQuality.auto];
  await _showMenuSheet(context, 'Quality', <Widget>[
    for (final StreamQuality quality in qualities)
      ListTile(
        selected: quality.id == state.quality?.id,
        leading: const Icon(Icons.high_quality_rounded),
        title: Text(quality.label),
        onTap: () {
          navigator.pop();
          ref.read(playbackControllerProvider.notifier).switchQuality(quality);
        },
      ),
  ]);
}

Future<void> _showSubtitleMenu(BuildContext context, WidgetRef ref) async {
  final NavigatorState navigator = Navigator.of(context);
  final PlaybackState state = ref.read(playbackControllerProvider);
  final PlaybackController playbackController = ref.read(
    playbackControllerProvider.notifier,
  );
  final PlayerSettingsController settingsController = ref.read(
    playerSettingsProvider.notifier,
  );
  final List<SubtitleTrack> tracks =
      state.server?.subtitles ?? const <SubtitleTrack>[];
  await _showMenuSheet(context, 'Subtitles', <Widget>[
    const _MenuSectionHeader('Track'),
    ListTile(
      selected: state.subtitle == null,
      leading: const Icon(Icons.subtitles_off_rounded),
      title: Text(context.t('Off')),
      onTap: () {
        navigator.pop();
        playbackController.selectSubtitle(null, const <SubtitleCue>[]);
      },
    ),
    for (final SubtitleTrack track in tracks)
      ListTile(
        selected: state.subtitle?.id == track.id,
        leading: const Icon(Icons.subtitles_rounded),
        title: Text(track.label),
        subtitle: track.language.isNotEmpty ? Text(track.language) : null,
        onTap: () async {
          navigator.pop();
          unawaited(settingsController.setSubtitlesEnabled(true));
          final List<SubtitleCue> cues = await loadSubtitleCues(track);
          if (!context.mounted) return;
          playbackController.selectSubtitle(track, cues);
        },
      ),
    const _SubtitleAppearanceTiles(),
  ]);
}

Future<void> _showSpeedMenu(BuildContext context, WidgetRef ref) async {
  final NavigatorState navigator = Navigator.of(context);
  final PlaybackState playback = ref.read(playbackControllerProvider);
  final PlayerSettings settings =
      ref.read(playerSettingsProvider).value ?? const PlayerSettings();
  final double active = displayedPlaybackSpeed(playback, settings);
  final PlayerEngine? engine = playback.engine;
  await _showMenuSheet(context, 'Speed', <Widget>[
    for (final double speed in playerPlaybackSpeedOptions)
      if (speed > (engine?.maxPlaybackSpeed ?? playerPlaybackSpeedOptions.last))
        const SizedBox.shrink()
      else if (engine == null)
        ListTile(
          selected: active == speed,
          leading: const Icon(Icons.speed_rounded),
          title: Text(speed == 1 ? context.t('Default') : '${speed}x'),
          onTap: () {
            navigator.pop();
            ref.read(playbackControllerProvider.notifier).setSpeed(speed);
          },
        )
      else
        ValueListenableBuilder<PlayerEngineState>(
          valueListenable: engine.state,
          builder:
              (
                BuildContext context,
                PlayerEngineState value,
                Widget? child,
              ) => ListTile(
                selected: value.playbackSpeed == speed,
                leading: const Icon(Icons.speed_rounded),
                title: Text(speed == 1 ? context.t('Default') : '${speed}x'),
                onTap: () {
                  navigator.pop();
                  ref.read(playbackControllerProvider.notifier).setSpeed(speed);
                },
              ),
        ),
  ]);
}

Future<void> _showEpisodes(
  BuildContext context,
  MediaPlaybackItem? item, {
  void Function(String href)? onSelect,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  await _showMenuSheet(context, 'Episodes', <Widget>[
    PlayerEpisodeList(
      seasons: item?.seasons ?? const <Season>[],
      currentId: item?.externalIds[LegacyJsNames.episodeHref],
      onSelect: onSelect == null
          ? null
          : (String href) {
              navigator.pop();
              onSelect(href);
            },
    ),
  ]);
}

Future<void> _showSettings(
  BuildContext context,
  WidgetRef ref, {
  required bool volumeControlsEnabled,
}) async {
  final state = ref.read(playbackControllerProvider);
  final item = state.item;
  final server = state.server;
  await _showMenuSheet(context, 'Player Settings', <Widget>[
    if (!kIsWeb && item != null && server?.addonDownload != null)
      ListTile(
        leading: const Icon(Icons.download_outlined),
        title: Text(context.t('Download this source')),
        onTap: () async {
          final messenger = ScaffoldMessenger.of(context);
          final added = await ref
              .read(downloadsProvider.notifier)
              .enqueueAddon(item, server!);
          if (context.mounted) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  context.t(
                    added
                        ? 'Added to Downloads'
                        : 'This source is already in Downloads.',
                  ),
                ),
              ),
            );
          }
        },
      ),
    _PlayerSettingsTiles(volumeControlsEnabled: volumeControlsEnabled),
  ]);
}

Future<void> _editSegments(
  BuildContext context,
  WidgetRef ref,
  MediaServer server,
  Duration duration,
) async {
  final provider = manualVideoSegmentsProvider(server.id);
  final List<VideoSegment> existing = await ref.read(provider.future);
  if (!context.mounted) return;
  final List<VideoSegment>? update = await showDialog<List<VideoSegment>>(
    context: context,
    builder: (_) => _EditSegmentsDialog(existing: existing, duration: duration),
  );
  if (update == null || !context.mounted) return;
  try {
    await saveManualVideoSegments(server.id, update);
    if (context.mounted) ref.invalidate(provider);
  } on Object {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.t('Could not save video segments.'))),
      );
    }
  }
}

class _EditSegmentsDialog extends StatefulWidget {
  const _EditSegmentsDialog({required this.existing, required this.duration});

  final List<VideoSegment> existing;
  final Duration duration;

  @override
  State<_EditSegmentsDialog> createState() => _EditSegmentsDialogState();
}

class _EditSegmentsDialogState extends State<_EditSegmentsDialog> {
  final TextEditingController _start = TextEditingController();
  final TextEditingController _end = TextEditingController();
  String _type = 'opening';
  bool _invalid = false;

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  VideoSegment? _input() {
    final double? start = double.tryParse(_start.text);
    final double? end = double.tryParse(_end.text);
    if (start == null ||
        end == null ||
        !start.isFinite ||
        !end.isFinite ||
        start < 0 ||
        end <= start ||
        end > widget.duration.inMilliseconds / 1000) {
      return null;
    }
    return VideoSegment.fromJson({
      'type': _type,
      'startMs': (start * 1000).round(),
      'endMs': (end * 1000).round(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.t('Correct video segments')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButton<String>(
          value: _type,
          items: [
            for (final String type in [
              'opening',
              'ending',
              'intro',
              'recap',
              'preview',
              'credits',
            ])
              DropdownMenuItem(value: type, child: Text(context.t(type))),
          ],
          onChanged: (String? value) {
            if (value != null) setState(() => _type = value);
          },
        ),
        TextField(
          controller: _start,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: context.t('Start in seconds')),
        ),
        TextField(
          controller: _end,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: context.t('End in seconds')),
        ),
        if (_invalid)
          Text(context.t('Enter a valid interval within this video.')),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.t('Cancel')),
      ),
      if (widget.existing.any((segment) => segment.type == _type))
        TextButton(
          onPressed: () => Navigator.pop(
            context,
            widget.existing.where((s) => s.type != _type).toList(),
          ),
          child: Text(context.t('Remove correction')),
        ),
      FilledButton(
        onPressed: () {
          final VideoSegment? segment = _input();
          if (segment == null) {
            setState(() => _invalid = true);
          } else {
            Navigator.pop(context, [
              ...widget.existing.where((s) => s.type != _type),
              segment,
            ]);
          }
        },
        child: Text(context.t('Save')),
      ),
    ],
  );
}

Future<void> _showMenuSheet(
  BuildContext context,
  String title,
  List<Widget> children,
) {
  final ThemeData theme = EditorialTheme.fromLegacy(Theme.of(context));
  final BottomSheetThemeData sheetTheme = theme.bottomSheetTheme;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: sheetTheme.backgroundColor,
    shape: sheetTheme.shape,
    constraints: const BoxConstraints(maxWidth: 560),
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    builder: (BuildContext sheetContext) {
      final size = MediaQuery.sizeOf(sheetContext);
      final compact = size.height < 600 || size.width < 480;
      final maxHeight = size.height * .92;
      Widget content = SheetList(
        header: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 16 : 20),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        sheetContext.t(title),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: compact
                            ? theme.textTheme.headlineMedium?.copyWith(
                                fontSize: 18,
                              )
                            : theme.textTheme.headlineMedium,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      sheetContext,
                    ).closeButtonTooltip,
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
        ),
        padding: compact
            ? const EdgeInsets.fromLTRB(8, 4, 8, 12)
            : const EdgeInsets.fromLTRB(20, 8, 20, 20),
        children: children,
      );
      if (TvPlatform.isAndroidTv) {
        content = _TvMenuSheetFocus(child: content);
      }
      // Give long labels and descriptions more room beside switches.
      return Theme(
        data: size.width < 400
            ? theme.copyWith(
                listTileTheme: theme.listTileTheme.copyWith(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  horizontalTitleGap: 8,
                  minLeadingWidth: 24,
                ),
              )
            : theme,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: compact ? maxHeight : math.min(600, maxHeight),
          ),
          child: SafeArea(top: false, child: content),
        ),
      );
    },
  );
}

class _TvMenuSheetFocus extends StatefulWidget {
  const _TvMenuSheetFocus({required this.child});

  final Widget child;

  @override
  State<_TvMenuSheetFocus> createState() => _TvMenuSheetFocusState();
}

class _TvMenuSheetFocusState extends State<_TvMenuSheetFocus> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'TvPlayerMenuSheet');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      _focusNode.nextFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final bool forward =
        event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.arrowRight;
    final bool backward =
        event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.arrowLeft;
    if (!forward && !backward) return KeyEventResult.ignored;

    final FocusNode? primary = FocusManager.instance.primaryFocus;
    final bool moved = forward
        ? (primary?.nextFocus() ?? node.nextFocus())
        : (primary?.previousFocus() ?? node.previousFocus());
    if (moved) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final BuildContext? focusedContext =
            FocusManager.instance.primaryFocus?.context;
        if (focusedContext == null) return;
        Scrollable.ensureVisible(
          focusedContext,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          alignmentPolicy: forward
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        );
      });
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: widget.child,
      ),
    );
  }
}
