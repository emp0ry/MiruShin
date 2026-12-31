part of '../player_page.dart';

class _PlayerSettingsTiles extends ConsumerWidget {
  const _PlayerSettingsTiles({required this.volumeControlsEnabled});

  final bool volumeControlsEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlayerSettings settings =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final bool discordEnabled = ref.watch(
      settingsProvider.select((s) => s.discordRpcEnabled),
    );
    final List<PlayerBackend> backends = availablePlayerBackends();
    final PlayerBackend selectedBackend = visiblePlayerBackend(
      settings.playerBackend,
    );
    final (MediaServer? server, Duration duration) = ref.watch(
      playbackControllerProvider.select(
        (state) =>
            (state.server, state.engine?.value.duration ?? Duration.zero),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (server?.timing != null && duration > Duration.zero)
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(context.t('Correct video segments')),
            onTap: () => _editSegments(context, ref, server!, duration),
          ),
        ListTile(
          leading: const Icon(Icons.smart_display_rounded),
          title: Text(context.t('Player engine')),
          subtitle: Text(
            '${context.t(selectedBackend.title)} · '
            '${context.t('Reloads current stream.')}',
          ),
          onTap: () async {
            final PlayerBackend? picked = await showDialog<PlayerBackend>(
              context: context,
              builder: (BuildContext context) => SimpleDialog(
                title: Text(context.t('Player engine')),
                children: <Widget>[
                  RadioGroup<PlayerBackend>(
                    groupValue: selectedBackend,
                    onChanged: (PlayerBackend? value) =>
                        Navigator.pop(context, value),
                    child: Column(
                      children: backends
                          .map(
                            (PlayerBackend backend) =>
                                RadioListTile<PlayerBackend>(
                                  value: backend,
                                  title: Text(context.t(backend.title)),
                                  subtitle: Text(
                                    context.t(backend.description),
                                  ),
                                ),
                          )
                          .toList(growable: false),
                    ),
                  ),
                ],
              ),
            );
            if (picked != null) {
              await ref
                  .read(playbackControllerProvider.notifier)
                  .reloadWithBackend(picked);
            }
          },
        ),
        CompactSwitchTile(
          value: settings.seekPreviewsEnabled,
          secondary: const Icon(Icons.image_rounded),
          title: Text(context.t('Player progress preview')),
          subtitle: Text(
            context.t(
              'Show thumbnail previews while seeking. Turn off to save data.',
            ),
          ),
          onChanged: (bool value) => ref
              .read(playerSettingsProvider.notifier)
              .setSeekPreviewsEnabled(value),
        ),
        if (!kIsWeb && settings.seekPreviewsEnabled)
          ListTile(
            leading: const Icon(Icons.auto_awesome_motion_rounded),
            title: Text(context.t('Seek previews')),
            subtitle: Text(
              '${context.t(settings.seekPreviewMode.title)} · '
              '${context.t(settings.seekPreviewMode.description)}',
            ),
            onTap: () async {
              final SeekPreviewMode? picked = await showDialog<SeekPreviewMode>(
                context: context,
                builder: (BuildContext context) => SimpleDialog(
                  title: Text(context.t('Seek previews')),
                  children: <Widget>[
                    RadioGroup<SeekPreviewMode>(
                      groupValue: settings.seekPreviewMode,
                      onChanged: (SeekPreviewMode? value) =>
                          Navigator.pop(context, value),
                      child: Column(
                        children: SeekPreviewMode.values
                            .map(
                              (SeekPreviewMode mode) =>
                                  RadioListTile<SeekPreviewMode>(
                                    value: mode,
                                    title: Text(context.t(mode.title)),
                                    subtitle: Text(context.t(mode.description)),
                                  ),
                            )
                            .toList(growable: false),
                      ),
                    ),
                  ],
                ),
              );
              if (picked != null) {
                await ref
                    .read(playerSettingsProvider.notifier)
                    .setSeekPreviewMode(picked);
              }
            },
          ),
        ListTile(
          leading: const Icon(Icons.keyboard_rounded),
          title: Text(context.t('Keyboard shortcuts')),
          subtitle: Text(context.t('Keys & touch gestures')),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _showMenuSheet(context, 'Player controls', <Widget>[
            PlayerShortcutsView(
              seekSeconds: settings.seekInterval.inSeconds,
              diagnosticsEnabled: settings.diagnosticsEnabled,
              horizontalSwipeSeekEnabled: settings.horizontalSwipeSeekEnabled,
              volumeControlsEnabled: volumeControlsEnabled,
              pipSupported:
                  BrowserDisplay().supportsPip ||
                  NativePlayerService.isSupported ||
                  ref.read(pipControllerProvider).isSupported,
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(context.t('Close')),
              ),
            ),
          ]),
        ),
        CompactSwitchTile(
          value: settings.useAniSkip,
          secondary: const Icon(Icons.av_timer_rounded),
          title: Text(context.t('Use AniSkip')),
          subtitle: Text(context.t('Fetch OP/ED times from AniSkip & Anira')),
          onChanged: (bool value) =>
              ref.read(playerSettingsProvider.notifier).setUseAniSkip(value),
        ),
        if (settings.useAniSkip)
          ListTile(
            leading: const Icon(Icons.source_rounded),
            title: Text(context.t('Skip marks source')),
            subtitle: Text(
              settings.skipMarkersSource == SkipMarkersSource.addon
                  ? context.t('Addon')
                  : context.t('MiruShin (AniSkip & Anira)'),
            ),
            onTap: () async {
              final SkipMarkersSource?
              picked = await showDialog<SkipMarkersSource>(
                context: context,
                builder: (BuildContext context) => SimpleDialog(
                  title: Text(context.t('Primary skip marks source')),
                  children: <Widget>[
                    RadioGroup<SkipMarkersSource>(
                      groupValue: settings.skipMarkersSource,
                      onChanged: (SkipMarkersSource? v) =>
                          Navigator.pop(context, v),
                      child: Column(
                        children: <Widget>[
                          RadioListTile<SkipMarkersSource>(
                            value: SkipMarkersSource.addon,
                            title: Text(context.t('Addon')),
                            subtitle: Text(
                              context.t(
                                'Addon data takes priority; AniSkip & Anira fill gaps',
                              ),
                            ),
                          ),
                          RadioListTile<SkipMarkersSource>(
                            value: SkipMarkersSource.mirushin,
                            title: Text(context.t('MiruShin')),
                            subtitle: Text(
                              context.t(
                                'AniSkip & Anira take priority; addon fills gaps',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
              if (picked != null) {
                await ref
                    .read(playerSettingsProvider.notifier)
                    .setSkipMarkersSource(picked);
              }
            },
          ),
        CompactSwitchTile(
          value: settings.autoSkipOpening,
          secondary: const Icon(Icons.skip_next_rounded),
          title: Text(context.t('Auto-skip OP')),
          onChanged: (bool value) => ref
              .read(playerSettingsProvider.notifier)
              .setAutoSkipOpening(value),
        ),
        if (!settings.autoSkipOpening)
          CompactSwitchTile(
            value: settings.showSkipOpeningButton,
            secondary: const Icon(Icons.fast_forward_rounded),
            title: Text(context.t('Skip OP button')),
            onChanged: (bool value) => ref
                .read(playerSettingsProvider.notifier)
                .setShowSkipOpeningButton(value),
          ),
        CompactSwitchTile(
          value: settings.autoSkipEnding,
          secondary: const Icon(Icons.skip_next_rounded),
          title: Text(context.t('Auto-skip ED')),
          onChanged: (bool value) => ref
              .read(playerSettingsProvider.notifier)
              .setAutoSkipEnding(value),
        ),
        if (!settings.autoSkipEnding)
          CompactSwitchTile(
            value: settings.showSkipEndingButton,
            secondary: const Icon(Icons.last_page_rounded),
            title: Text(context.t('Skip ED button')),
            onChanged: (bool value) => ref
                .read(playerSettingsProvider.notifier)
                .setShowSkipEndingButton(value),
          ),
        CompactSwitchTile(
          value: settings.autoplayNext,
          secondary: const Icon(Icons.play_circle_outline_rounded),
          title: Text(context.t('Auto next episode')),
          onChanged: (bool value) =>
              ref.read(playerSettingsProvider.notifier).setAutoplayNext(value),
        ),
        if (!settings.autoplayNext)
          CompactSwitchTile(
            value: settings.showNextEpisodeButton,
            secondary: const Icon(Icons.skip_next_rounded),
            title: Text(context.t('Next episode button')),
            onChanged: (bool value) => ref
                .read(playerSettingsProvider.notifier)
                .setShowNextEpisodeButton(value),
          ),
        if (DiscordRpcService.isSupported)
          CompactSwitchTile(
            value: discordEnabled && settings.discordRpcEnabled,
            secondary: const Icon(Icons.hub_rounded),
            title: Text(context.t('Discord RPC')),
            subtitle: Text(
              context.t(
                'Share this playback to Discord while the app setting is enabled',
              ),
            ),
            onChanged: discordEnabled
                ? ref.read(playerSettingsProvider.notifier).setDiscordRpcEnabled
                : null,
          ),
        CompactSwitchTile(
          value: settings.autoAnilistSync,
          secondary: const Icon(Icons.sync_rounded),
          title: Text(context.t('Auto Progress')),
          subtitle: Text(
            context.t(
              'At 85%, mark an episode watched or a chapter read and sync with connected trackers.',
            ),
          ),
          onChanged: (bool value) => ref
              .read(playerSettingsProvider.notifier)
              .setAutoAnilistSync(value),
        ),
        if (!TvPlatform.isAndroidTv)
          CompactSwitchTile(
            value: settings.shrinkOnBack,
            secondary: const Icon(Icons.picture_in_picture_alt_rounded),
            title: Text(context.t('Shrink instead of closing')),
            subtitle: Text(
              context.t(
                'Back keeps the video playing in a small window over MiruShin.',
              ),
            ),
            onChanged: ref
                .read(playerSettingsProvider.notifier)
                .setShrinkOnBack,
          ),
        CompactSwitchTile(
          value: settings.horizontalSwipeSeekEnabled,
          secondary: const Icon(Icons.swipe_rounded),
          title: Text(context.t('Horizontal swipe seeking')),
          subtitle: Text(
            context.t('Drag horizontally across the player to seek.'),
          ),
          onChanged: (bool value) => ref
              .read(playerSettingsProvider.notifier)
              .setHorizontalSwipeSeekEnabled(value),
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS)
          CompactSwitchTile(
            value: settings.macosEdgeToEdgeFullscreen,
            secondary: const Icon(Icons.fullscreen_rounded),
            title: Text(context.t('Use the entire display in fullscreen')),
            subtitle: Text(
              context.t(
                'Use the space beside the camera on the current desktop. Keep the selected video zoom.',
              ),
            ),
            onChanged: ref
                .read(playerSettingsProvider.notifier)
                .setMacosEdgeToEdgeFullscreen,
          ),
        ListTile(
          leading: const Icon(Icons.keyboard_double_arrow_right_rounded),
          title: Text(context.t('Seek interval')),
          subtitle: Text(
            context.tf('{count}s', <String, Object?>{
              'count': settings.seekInterval.inSeconds,
            }),
          ),
          onTap: () async {
            final int? seconds = await showDialog<int>(
              context: context,
              builder: (BuildContext context) => SimpleDialog(
                title: Text(context.t('Seek interval')),
                children: <Widget>[
                  for (final int value in <int>[5, 10, 15, 30, 60])
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(context, value),
                      child: Text(
                        context.tf('{count}s', <String, Object?>{
                          'count': value,
                        }),
                      ),
                    ),
                ],
              ),
            );
            if (seconds != null) {
              await ref
                  .read(playerSettingsProvider.notifier)
                  .setSeekInterval(Duration(seconds: seconds));
            }
          },
        ),
        const PlayerDiagnosticsControls(),
      ],
    );
  }
}

class _SubtitleAppearanceTiles extends ConsumerWidget {
  const _SubtitleAppearanceTiles();

  static const List<(String, int)> _presetColors = <(String, int)>[
    ('White', 0xFFFFFFFF),
    ('Yellow', 0xFFFFF176),
    ('Cyan', 0xFF80DEEA),
    ('Green', 0xFFA5D6A7),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PlayerSettings s =
        ref.watch(playerSettingsProvider).value ?? const PlayerSettings();
    final PlayerSettingsController ctrl = ref.read(
      playerSettingsProvider.notifier,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Divider(height: 24),
        const _MenuSectionHeader('Appearance'),
        ListTile(
          leading: const Icon(Icons.format_size_rounded),
          title: Text(context.t('Font size')),
          trailing: _StepRow(
            value: '${s.subtitleFontSize.round()}px',
            onDecrement: s.subtitleFontSize > 12
                ? () => ctrl.setSubtitleFontSize(s.subtitleFontSize - 2)
                : null,
            onIncrement: s.subtitleFontSize < 48
                ? () => ctrl.setSubtitleFontSize(s.subtitleFontSize + 2)
                : null,
          ),
        ),
        // A focused Slider consumes every D-pad arrow, so on TV the slider
        // tiles become +/- steppers instead.
        if (TvPlatform.isAndroidTv)
          ListTile(
            leading: const Icon(Icons.vertical_align_bottom_rounded),
            title: Text(context.t('Position')),
            trailing: _StepRow(
              value: s.subtitleBottomOffset.round().toString(),
              onDecrement: s.subtitleBottomOffset > 20
                  ? () => ctrl.setSubtitleBottomOffset(
                      (s.subtitleBottomOffset - 10).clamp(20.0, 300.0),
                    )
                  : null,
              onIncrement: s.subtitleBottomOffset < 300
                  ? () => ctrl.setSubtitleBottomOffset(
                      (s.subtitleBottomOffset + 10).clamp(20.0, 300.0),
                    )
                  : null,
            ),
          )
        else
          ListTile(
            leading: const Icon(Icons.vertical_align_bottom_rounded),
            title: Text(context.t('Position')),
            subtitle: Slider(
              value: s.subtitleBottomOffset.clamp(20.0, 300.0),
              min: 20,
              max: 300,
              divisions: 28,
              label: s.subtitleBottomOffset.round().toString(),
              onChanged: (double v) => ctrl.setSubtitleBottomOffset(v),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.palette_rounded),
          title: Text(context.t('Text color')),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: _presetColors
                .map(((String, int) c) {
                  final bool selected = s.subtitleTextColor == c.$2;
                  return Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: TvFocusable(
                      onTap: () => ctrl.setSubtitleTextColor(c.$2),
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: Color(c.$2),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected
                                ? Theme.of(context).colorScheme.primary
                                : Colors.white30,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  );
                })
                .toList(growable: false),
          ),
        ),
        CompactSwitchTile(
          secondary: const Icon(Icons.opacity_rounded),
          title: Text(context.t('Text background')),
          value: s.subtitleHasBackground,
          onChanged: (bool v) => ctrl.setSubtitleHasBackground(v),
        ),
        if (s.subtitleHasBackground && TvPlatform.isAndroidTv)
          ListTile(
            leading: const Icon(Icons.blur_on_rounded),
            title: Text(context.t('Background opacity')),
            trailing: _StepRow(
              value: '${(s.subtitleBackgroundOpacity * 100).round()}%',
              onDecrement: s.subtitleBackgroundOpacity > 0
                  ? () => ctrl.setSubtitleBackgroundOpacity(
                      (s.subtitleBackgroundOpacity - 0.05).clamp(0.0, 1.0),
                    )
                  : null,
              onIncrement: s.subtitleBackgroundOpacity < 1
                  ? () => ctrl.setSubtitleBackgroundOpacity(
                      (s.subtitleBackgroundOpacity + 0.05).clamp(0.0, 1.0),
                    )
                  : null,
            ),
          )
        else if (s.subtitleHasBackground)
          ListTile(
            leading: const Icon(Icons.blur_on_rounded),
            title: Text(context.t('Background opacity')),
            subtitle: Slider(
              value: s.subtitleBackgroundOpacity.clamp(0.0, 1.0),
              divisions: 20,
              label: '${(s.subtitleBackgroundOpacity * 100).round()}%',
              onChanged: (double v) => ctrl.setSubtitleBackgroundOpacity(v),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.schedule_rounded),
          title: Text(context.t('Delay')),
          trailing: _StepRow(
            value: '${s.subtitleDelay.inMilliseconds}ms',
            onDecrement: () => ctrl.setSubtitleDelay(
              Duration(milliseconds: s.subtitleDelay.inMilliseconds - 500),
            ),
            onIncrement: () => ctrl.setSubtitleDelay(
              Duration(milliseconds: s.subtitleDelay.inMilliseconds + 500),
            ),
          ),
        ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.value,
    required this.onDecrement,
    required this.onIncrement,
  });

  final String value;
  final VoidCallback? onDecrement;
  final VoidCallback? onIncrement;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: 32,
          height: 32,
          child: IconButton(
            icon: const Icon(Icons.remove_rounded),
            onPressed: onDecrement,
            iconSize: 18,
            padding: EdgeInsets.zero,
          ),
        ),
        SizedBox(
          width: 64,
          child: Text(
            value,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        SizedBox(
          width: 32,
          height: 32,
          child: IconButton(
            icon: const Icon(Icons.add_rounded),
            onPressed: onIncrement,
            iconSize: 18,
            padding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }
}
