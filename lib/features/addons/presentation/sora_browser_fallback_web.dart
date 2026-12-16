import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web/web.dart' as web;

import '../../../app/localization/app_localizations.dart';
import '../../../shared/models/media_item.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../application/legacy_addon_access.dart';
import '../application/sora_addons_provider.dart';
import '../data/sora_bridge_web.dart';
import '../domain/sora_browser_links.dart';
import '../domain/sora_models.dart';

Set<String> _hosts() {
  final hosts = soraConnection()['hosts'];
  return hosts is List ? hosts.whereType<String>().toSet() : const {};
}

Widget soraBrowserFallback(
  MediaItem item,
  SoraSearchResult source,
  SoraEpisode episode,
) {
  return Consumer(
    builder: (context, ref, _) {
      final addon = ref.watch(soraAddonsProvider).byId(source.addonId);
      if (addon == null ||
          !addon.enabled ||
          ref.watch(legacyAddonAccessProvider).value?.allows(source.addonId) !=
              true ||
          !ref.watch(metadataContentPolicyProvider).allowsSources(item)) {
        return const SizedBox.shrink();
      }
      final links = soraBrowserLinks(
        source: source,
        episode: episode,
        hosts: _hosts(),
        baseUrl: addon.manifest.baseUrl,
      );
      if (links.isEmpty) return const SizedBox.shrink();

      bool permitted(SoraBrowserLink link) =>
          ref.context.mounted &&
          _hosts().contains(link.uri.host) &&
          ref.read(legacyAddonAccessProvider).value?.allows(source.addonId) ==
              true &&
          ref.read(soraAddonsProvider).byId(source.addonId) == addon &&
          ref.read(metadataContentPolicyProvider).allowsSources(item);

      final first = links.first;
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: FilledButton.icon(
          icon: Icon(
            first.player ? Icons.play_circle_outline : Icons.web,
            size: 20,
          ),
          label: Text(
            context.tf(
              first.player
                  ? 'Open player on {host}'
                  : 'Open title page on {host}',
              {'host': first.uri.host},
            ),
          ),
          onPressed: () {
            if (!permitted(first)) return;
            showDialog<void>(
              context: context,
              builder: (context) => _SourceDialog(
                links: links,
                episode: episode.displayNumber,
                permitted: permitted,
              ),
            );
          },
        ),
      );
    },
  );
}

class _SourceDialog extends StatefulWidget {
  const _SourceDialog({
    required this.links,
    required this.episode,
    required this.permitted,
  });
  final List<SoraBrowserLink> links;
  final String episode;
  final bool Function(SoraBrowserLink link) permitted;

  @override
  State<_SourceDialog> createState() => _SourceDialogState();
}

class _SourceDialogState extends State<_SourceDialog> {
  int index = 0;

  @override
  Widget build(BuildContext context) {
    final link = widget.links[index];
    final host = link.uri.host;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(maxWidth: 1120, maxHeight: 820),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    host,
                    style: Theme.of(context).textTheme.titleMedium,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: context.t('Open in new tab'),
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () {
                    if (widget.permitted(link)) {
                      web.window.open(
                        link.uri.toString(),
                        '_blank',
                        'noopener,noreferrer',
                      );
                    }
                  },
                ),
                IconButton(
                  tooltip: context.t('Close'),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          if (widget.links.length > 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownButton<int>(
                value: index,
                isExpanded: true,
                items: [
                  for (final (i, choice) in widget.links.indexed)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        [
                          if (choice.label.isNotEmpty) choice.label,
                          choice.uri.host,
                          '#${i + 1}',
                        ].join(' · '),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (i) {
                  if (i != null && widget.permitted(widget.links[i])) {
                    setState(() => index = i);
                  }
                },
              ),
            ),
          if (!link.player)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                context.tf('Select episode {number} on the source page.', {
                  'number': widget.episode,
                }),
              ),
            ),
          Expanded(
            child: HtmlElementView.fromTagName(
              key: ValueKey(link.uri),
              tagName: 'iframe',
              onElementCreated: (element) {
                if (!mounted || !widget.permitted(link)) return;
                final frame = element as web.HTMLIFrameElement;
                frame
                  ..title = host
                  ..referrerPolicy = 'no-referrer'
                  ..setAttribute('sandbox', 'allow-scripts allow-presentation')
                  ..setAttribute('allow', 'fullscreen; picture-in-picture')
                  ..setAttribute('allowfullscreen', '')
                  ..style.border = '0'
                  ..style.width = '100%'
                  ..style.height = '100%'
                  ..src = link.uri.toString();
              },
            ),
          ),
        ],
      ),
    );
  }
}
