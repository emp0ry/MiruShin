import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/widgets/sheet_list.dart';
import '../../player/domain/player_models.dart';
import '../../watch/domain/normalized_models.dart';

/// Keep protected media handles attached to their original server. Never
/// reconstruct an addon URL or headers from a display label.
Future<MediaPlaybackItem?> chooseAddonStream(
  BuildContext context,
  MediaPlaybackItem item,
) async {
  if (item.servers.isEmpty) return null;
  final chosen = await showModalBottomSheet<MediaServer>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    elevation: 0,
    showDragHandle: false,
    builder: (_) => StreamReadySheet.network(item: item),
  );
  return chosen == null ? null : item.startingWith(chosen);
}

// Choose stream sheet

class StreamReadySheet extends StatefulWidget {
  const StreamReadySheet({
    super.key,
    required this.bundle,
    required this.onPlay,
    this.actionLabel,
    this.actionIcon = Icons.play_arrow_rounded,
  }) : item = null;

  const StreamReadySheet.network({
    super.key,
    required MediaPlaybackItem this.item,
  }) : bundle = null,
       onPlay = null,
       actionLabel = null,
       actionIcon = Icons.play_arrow_rounded;

  final MediaPlaybackItem? item;
  final NormalizedStreamBundle? bundle;
  final ValueChanged<NormalizedStreamBundle>? onPlay;
  final String? actionLabel;
  final IconData actionIcon;

  @override
  State<StreamReadySheet> createState() => StreamReadySheetState();
}

class StreamReadySheetState extends State<StreamReadySheet> {
  late int _selectedIndex;
  late int _selectedVoiceOverIndex;
  late int _selectedQualityIndex;

  @override
  void initState() {
    super.initState();
    if (widget.item != null) {
      _selectedIndex = _selectedVoiceOverIndex = _selectedQualityIndex = 0;
      return;
    }
    _selectedIndex = widget.bundle!.availableServers.indexWhere(
      (NormalizedServer s) => s.id == widget.bundle!.selectedServer.id,
    );
    if (_selectedIndex < 0) _selectedIndex = 0;
    _selectedVoiceOverIndex = widget.bundle!.availableVoiceOvers.indexWhere(
      (NormalizedVoiceOver v) => v.id == widget.bundle!.selectedVoiceOver?.id,
    );
    if (_selectedVoiceOverIndex < 0) _selectedVoiceOverIndex = 0;
    _selectedQualityIndex = _initialQualityIndex;
  }

  int get _initialQualityIndex {
    final List<NormalizedServer> servers = widget.bundle!.availableServers;
    if (servers.isEmpty || _selectedIndex >= servers.length) return 0;
    final List<NormalizedQuality> qualities = servers[_selectedIndex].qualities;
    final String? selectedLabel = widget.bundle!.selectedQuality?.label;
    final int index = qualities.indexWhere(
      (NormalizedQuality q) => q.label == selectedLabel,
    );
    return index < 0 ? 0 : index;
  }

  // A server can carry one voiceover, so the two choices follow each other.
  void _selectServer(int index) => setState(() {
    _selectedIndex = index;
    _selectedQualityIndex = 0;
    final bundle = widget.bundle!;
    final voiceover = bundle.availableVoiceOvers.indexWhere(
      (v) => v.id == bundle.availableServers[index].voiceoverId,
    );
    if (voiceover >= 0) _selectedVoiceOverIndex = voiceover;
  });

  void _selectVoiceOver(int index) => setState(() {
    _selectedVoiceOverIndex = index;
    final servers = widget.bundle!.availableServers;
    final id = widget.bundle!.availableVoiceOvers[index].id;
    final current = servers[_selectedIndex];
    if (current.voiceoverId == id) return;
    var server = servers.indexWhere(
      (s) => s.voiceoverId == id && s.title == current.title,
    );
    if (server < 0) server = servers.indexWhere((s) => s.voiceoverId == id);
    if (server < 0) return;
    _selectedIndex = server;
    _selectedQualityIndex = 0;
  });

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final network = widget.item?.servers;
    if (network != null && network.isNotEmpty) {
      return _networkChoices(context, network, palette);
    }
    final labels = [
      for (final server
          in widget.bundle?.availableServers ?? const <NormalizedServer>[])
        context.l10n.numbered(server.title),
    ];
    final voiceovers =
        widget.bundle?.availableVoiceOvers ?? const <NormalizedVoiceOver>[];
    final qualities = labels.isEmpty
        ? const <NormalizedQuality>[]
        : widget.bundle!.availableServers[_selectedIndex].qualities;

    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 480 || size.height < 600;
    return Container(
      margin: EdgeInsets.all(compact ? AppSpacing.sm : AppSpacing.lg),
      padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.xl),
      decoration: BoxDecoration(
        color: palette.surfaceColor,
        borderRadius: AppRadius.all(AppRadius.xxl),
        border: Border.all(color: palette.borderColor),
      ),
      child: SafeArea(
        child: SheetList(
          showDragHandle: false,
          header: Row(
            children: <Widget>[
              const Icon(Icons.play_circle_outline_rounded),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  context.t('Choose Stream'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          footer: labels.isEmpty
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton.icon(
                      onPressed: () {
                        final bundle = widget.bundle!;
                        var selected = bundle.withServer(
                          bundle.availableServers[_selectedIndex],
                        );
                        if (qualities.isNotEmpty) {
                          final int qualityIndex =
                              _selectedQualityIndex < qualities.length
                              ? _selectedQualityIndex
                              : 0;
                          selected = selected.withQuality(
                            qualities[qualityIndex],
                          );
                        }
                        if (voiceovers.length > 1) {
                          selected = selected.withVoiceOver(
                            voiceovers[_selectedVoiceOverIndex],
                          );
                        }
                        widget.onPlay!(selected);
                      },
                      icon: Icon(widget.actionIcon),
                      label: Text(widget.actionLabel ?? context.t('Play')),
                    ),
                  ),
                ),
          children: [
            if (labels.isNotEmpty) ...<Widget>[
              if (!compact) const SizedBox(height: AppSpacing.lg),
              if (labels.length > 1) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    for (int i = 0; i < labels.length; i++)
                      ChoiceChip(
                        label: Text(labels[i], softWrap: true),
                        selected: _selectedIndex == i,
                        onSelected: (_) => _selectServer(i),
                      ),
                  ],
                ),
                SizedBox(height: compact ? AppSpacing.sm : AppSpacing.lg),
              ],
              if (qualities.length > 1) ...<Widget>[
                Text(
                  context.t('Quality'),
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    for (int i = 0; i < qualities.length; i++)
                      ChoiceChip(
                        label: Text(qualities[i].label),
                        selected: _selectedQualityIndex == i,
                        onSelected: (_) =>
                            setState(() => _selectedQualityIndex = i),
                      ),
                  ],
                ),
                SizedBox(height: compact ? AppSpacing.sm : AppSpacing.lg),
              ],
              if (voiceovers.length > 1) ...<Widget>[
                Text(
                  context.t('Soundtrack'),
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    for (int i = 0; i < voiceovers.length; i++)
                      ChoiceChip(
                        label: Text(voiceovers[i].label),
                        selected: _selectedVoiceOverIndex == i,
                        onSelected: (_) => _selectVoiceOver(i),
                      ),
                  ],
                ),
                SizedBox(height: compact ? AppSpacing.sm : AppSpacing.lg),
              ],
              if (!compact) const SizedBox(height: AppSpacing.lg),
            ] else ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                context.t('No streams available for this source.'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _networkChoices(
    BuildContext context,
    List<MediaServer> servers,
    AppThemeExtension palette,
  ) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        margin: const EdgeInsets.all(AppSpacing.md),
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: palette.surfaceColor,
          borderRadius: AppRadius.all(AppRadius.xxl),
          border: Border.all(color: palette.borderColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.play_circle_outline_rounded),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    context.t('Choose Stream'),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Flexible(
              child: ListView.separated(
                primary: false,
                shrinkWrap: true,
                itemCount: servers.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppSpacing.sm),
                itemBuilder: (context, i) {
                  final server = servers[i];
                  final selected = _selectedIndex == i;
                  final torrent = server.addonMedia?.isTorrent == true;
                  final lines = server.variantLines;
                  final heading = [
                    server.sourceName,
                    if (torrent) 'BitTorrent',
                    if (server.reportedSeeds case final seeds?)
                      context.tf('Reported seeds: {count}', {'count': seeds}),
                    '#${i + 1}',
                  ].join(' · ');
                  final summary = lines.isEmpty
                      ? (torrent ? null : server.name)
                      : lines.first;
                  return Semantics(
                    selected: selected,
                    button: true,
                    child: Material(
                      color: selected
                          ? theme.colorScheme.primary.withValues(alpha: 0.09)
                          : Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.all(AppRadius.md),
                        side: BorderSide(
                          color: selected
                              ? theme.colorScheme.primary
                              : palette.borderColor,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => setState(() => _selectedIndex = i),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      heading,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                    if (summary != null)
                                      Text(
                                        summary,
                                        style: theme.textTheme.titleSmall,
                                      ),
                                    if (lines.length > 1)
                                      Text(
                                        lines.skip(1).join('\n'),
                                        style: theme.textTheme.bodySmall,
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Icon(
                                selected
                                    ? Icons.check_circle_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                color: selected
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outline,
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.icon(
                onPressed: () =>
                    Navigator.pop(context, servers[_selectedIndex]),
                icon: Icon(widget.actionIcon),
                label: Text(context.t('Play')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
