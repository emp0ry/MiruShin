import 'dart:js_interop';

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

      return _SourceButton(
        key: ValueKey((source.addonId, episode.href)),
        links: links,
        episode: episode.displayNumber,
        permitted: permitted,
      );
    },
  );
}

class _SourceButton extends StatefulWidget {
  const _SourceButton({
    super.key,
    required this.links,
    required this.episode,
    required this.permitted,
  });
  final List<SoraBrowserLink> links;
  final String episode;
  final bool Function(SoraBrowserLink link) permitted;

  @override
  State<_SourceButton> createState() => _SourceButtonState();
}

class _SourceButtonState extends State<_SourceButton> {
  web.HTMLDialogElement? _dialog;

  @override
  void dispose() {
    _dialog?.remove();
    _dialog = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final first = widget.links.first;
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
        onPressed: _open,
      ),
    );
  }

  // Keep the controls and the frame in the same browser layer. Flutter's
  // canvas and accessibility overlays otherwise intercept each other's taps.
  void _open() {
    final links = widget.links;
    var current = links.first;
    if (_dialog != null || !widget.permitted(current)) return;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dialog = web.HTMLDialogElement()
      ..style.cssText =
          '''
        margin:auto;padding:0;border:0;border-radius:16px;overflow:hidden;
        width:min(1120px,calc(100% - 24px));height:min(820px,calc(100% - 24px));
        max-width:none;max-height:none;box-shadow:0 0 0 100vmax #0008;
        color-scheme:${dark ? 'dark' : 'light'};font:600 15px system-ui,sans-serif;
        background:${dark ? '#1b1c1e' : '#fff'};color:${dark ? '#f5f5f6' : '#1b1c1e'};
      ''';
    final content = web.HTMLDivElement()
      ..style.cssText = 'height:100%;display:flex;flex-direction:column;';
    final toolbar = web.HTMLDivElement()
      ..style.cssText =
          'display:flex;align-items:center;gap:6px;padding:6px 12px;';
    final host = web.HTMLSpanElement()
      ..style.cssText =
          'flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;';
    toolbar.append(host);
    void button(String icon, String label, VoidCallback click) {
      final el = web.HTMLButtonElement()
        ..type = 'button'
        ..title = label
        ..setAttribute('aria-label', label)
        ..style.cssText =
            'width:40px;height:40px;cursor:pointer;border:0;border-radius:12px;color:inherit;background:#8882;font-size:24px;'
        ..textContent = icon;
      el.addEventListener('click', ((web.Event e) => click()).toJS);
      toolbar.append(el);
    }

    button('↗', context.t('Open in new tab'), () {
      if (mounted && widget.permitted(current)) {
        web.window.open(
          current.uri.toString(),
          '_blank',
          'noopener,noreferrer',
        );
      }
    });
    button('×', context.t('Close'), () => dialog.close());
    content.append(toolbar);
    final frame = web.HTMLIFrameElement()
      ..referrerPolicy = 'no-referrer'
      ..setAttribute('sandbox', 'allow-scripts')
      ..setAttribute('allow', 'fullscreen; picture-in-picture')
      ..setAttribute('allowfullscreen', '')
      ..style.cssText = 'flex:1;min-height:0;width:100%;border:none;';
    void select(SoraBrowserLink next) {
      if (!mounted || !widget.permitted(next)) {
        dialog.close();
        return;
      }
      current = next;
      final name = next.uri.host;
      host.textContent = name;
      dialog.setAttribute('aria-label', name);
      frame.title = name;
      frame.src = next.uri.toString();
    }

    if (links.length > 1) {
      final voices = web.HTMLSelectElement()
        ..setAttribute('aria-label', context.t('Player'))
        ..style.cssText =
            'margin:0 12px 10px;padding:8px;font:inherit;border-radius:8px;border:1px solid #8887;cursor:pointer;';
      for (final (i, link) in links.indexed) {
        voices.append(
          web.HTMLOptionElement()
            ..textContent = [
              if (link.label.isNotEmpty) link.label,
              link.uri.host,
              '#${i + 1}',
            ].join(' · '),
        );
      }
      voices.addEventListener(
        'change',
        ((web.Event e) {
          final i = voices.selectedIndex;
          if (i >= 0 && i < links.length) select(links[i]);
        }).toJS,
      );
      content.append(voices);
    }
    if (!current.player) {
      content.append(
        web.HTMLDivElement()
          ..style.cssText =
              'text-align:center;padding:0 16px 10px;font-size:14px;'
          ..textContent = context.tf(
            'Select episode {number} on the source page.',
            {'number': widget.episode},
          ),
      );
    }
    content.append(frame);
    dialog.append(content);
    dialog.addEventListener(
      'close',
      ((web.Event e) {
        dialog.remove();
        _dialog = null;
      }).toJS,
    );
    web.document.body!.append(dialog);
    _dialog = dialog;
    dialog.showModal();
    select(current);
  }
}
