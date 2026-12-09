import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/deep_links/mirushin_deep_link_service.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/section_header.dart';
import '../application/universal_addons.dart';
import '../data/addon_media_session.dart';
import '../data/addon_transport.dart';
import '../protocol/addon_protocol.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';
import 'addon_catalog_page.dart';

class NetworkAddonsSection extends ConsumerStatefulWidget {
  const NetworkAddonsSection({super.key});

  @override
  ConsumerState<NetworkAddonsSection> createState() =>
      _NetworkAddonsSectionState();
}

class _NetworkAddonsSectionState extends ConsumerState<NetworkAddonsSection> {
  final Map<String, String> _status = {};
  final Set<String> _busy = {};
  final AddonCancellation _cancellation = AddonCancellation();

  final ValueNotifier<Uri?> _pending =
      MiruShinDeepLinkService.instance.pendingAddonInstall;

  @override
  void initState() {
    super.initState();
    _pending.addListener(_showInstallLink);
    _showInstallLink();
  }

  void _showInstallLink() {
    if (_pending.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pending.value case final Uri url when mounted) {
        _pending.value = null;
        if (addonTransportAvailable) _install(url.toString());
      }
    });
  }

  @override
  void dispose() {
    _pending.removeListener(_showInstallLink);
    _cancellation.cancel();
    super.dispose();
  }

  Future<void> _install([String value = '']) => showDialog<void>(
    context: context,
    builder: (_) => _NetworkInstallDialog(initialUrl: value),
  );

  Future<void> _action(
    NetworkAddon addon,
    Future<void> Function() operation, {
    String? success,
  }) async {
    setState(() => _busy.add(addon.key));
    try {
      await operation();
      if (mounted && success != null) {
        setState(() => _status[addon.key] = success);
      }
    } on Object catch (error) {
      final String message = error is AddonException
          ? error.message
          : 'The addon could not be changed.';
      if (mounted) setState(() => _status[addon.key] = message);
    } finally {
      if (mounted) setState(() => _busy.remove(addon.key));
    }
  }

  Future<void> _configureTorrent() async {
    final TextEditingController input = TextEditingController();
    try {
      final String? updated = await showDialog<String>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          scrollable: true,
          title: Text(context.t('Local torrent companion')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.t(
                  'Use a companion you run on this device. It connects to peers when you play a torrent.',
                ),
              ),
              TextField(
                controller: input,
                decoration: InputDecoration(
                  labelText: context.t('Loopback companion URL'),
                ),
                obscureText: true,
                autocorrect: false,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.t('Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, ''),
              child: Text(context.t('Disable')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, input.text.trim()),
              child: Text(context.t('Save')),
            ),
          ],
        ),
      );
      if (updated == null || !mounted) return;
      if (updated.isNotEmpty) TorrentCompanion(updated);
      await ref.read(addonStorageProvider).writeAddonTorrentCompanion(updated);
      if (mounted) ref.invalidate(addonTorrentCompanionProvider);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t(
                error is AddonException
                    ? error.message
                    : 'Could not save the torrent companion.',
              ),
            ),
          ),
        );
      }
    } finally {
      input.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<NetworkAddon>> addons = ref.watch(
      universalAddonsProvider,
    );
    final UniversalAddons controller = ref.read(
      universalAddonsProvider.notifier,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(title: context.t('Installed Addons')),
        const SizedBox(height: AppSpacing.sm),
        if (addonTransportAvailable)
          FilledButton.icon(
            onPressed: addons.hasValue ? _install : null,
            icon: const Icon(Icons.add_link_rounded),
            label: Text(context.t('Install from URL')),
          )
        else
          Text(
            context.t(
              'Open MiruShin on HTTPS or localhost to use network addons.',
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        if (!kIsWeb && torrentBuildIncluded && addonMediaPlaybackAvailable)
          OutlinedButton(
            onPressed: _configureTorrent,
            child: Text(context.t('Local torrent companion')),
          ),
        if (addons.isLoading) const LinearProgressIndicator(),
        if (addons.hasError)
          Text(
            addons.error is AddonException
                ? (addons.error! as AddonException).message
                : context.t('The addon registry is unavailable.'),
          ),
        if (addonTransportAvailable && addons.value != null)
          for (final bool extended in [false, true]) ...[
            SectionHeader(
              title: context.t(
                extended ? 'MiruShin Extended Addons' : 'Stremio Addons',
              ),
            ),
            if (!addons.value!.any(
              (addon) => (addon.capabilities != null) == extended,
            ))
              Padding(
                padding: const EdgeInsets.only(
                  top: AppSpacing.sm,
                  bottom: AppSpacing.md,
                ),
                child: Text(context.t('No addons installed.')),
              ),
            for (final (int index, NetworkAddon addon) in addons.value!.indexed)
              if ((addon.capabilities != null) == extended)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                addon.manifest.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            Switch(
                              value: addon.enabled,
                              onChanged: _busy.contains(addon.key)
                                  ? null
                                  : (bool enabled) => _action(
                                      addon,
                                      () => controller.setEnabled(
                                        addon.key,
                                        enabled,
                                      ),
                                    ),
                            ),
                          ],
                        ),
                        Text('${addon.url.host} · ${addon.manifest.version}'),
                        Text(context.t('Code runs on the addon server.')),
                        Text(
                          context.t(
                            addon.allowLocal
                                ? 'Local network access authorized for this origin.'
                                : 'Connection to public servers only.',
                          ),
                        ),
                        Text(
                          {
                            ...addon.manifest.resources,
                            ...?addon.capabilities?.versions.keys,
                          }.join(' · '),
                        ),
                        if (_status[addon.key] case final String status)
                          Text(context.t(status)),
                        Wrap(
                          spacing: AppSpacing.sm,
                          children: [
                            if (addon.enabled &&
                                (addon.manifest.catalogs.isNotEmpty ||
                                    addon.capabilities?.catalogs.isNotEmpty ==
                                        true ||
                                    addon.manifest
                                        .typesFor('stream')
                                        .isNotEmpty ||
                                    addon.manifest
                                        .typesFor('meta')
                                        .isNotEmpty) &&
                                AddonContentPolicy.current.allows([
                                  addon.rating,
                                ]))
                              TextButton(
                                onPressed: () =>
                                    Navigator.of(context).push<void>(
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            AddonCatalogPage(addon: addon),
                                      ),
                                    ),
                                child: Text(context.t('Browse')),
                              ),
                            TextButton(
                              onPressed: _busy.contains(addon.key)
                                  ? null
                                  : () => _action(addon, () async {
                                      if (!await launchUrl(
                                        addon.configureUrl,
                                        mode: LaunchMode.externalApplication,
                                      )) {
                                        throw const AddonException(
                                          'Could not open addon configuration.',
                                        );
                                      }
                                    }),
                              child: Text(context.t('Configure')),
                            ),
                            TextButton(
                              onPressed: _busy.contains(addon.key)
                                  ? null
                                  : () => _action(
                                      addon,
                                      () => controller.refresh(
                                        addon,
                                        _cancellation,
                                      ),
                                      success: 'Connected. Manifest refreshed.',
                                    ),
                              child: Text(context.t('Check for updates')),
                            ),
                            IconButton(
                              tooltip: context.t('Move addon up'),
                              onPressed: index == 0 || _busy.contains(addon.key)
                                  ? null
                                  : () => _action(
                                      addon,
                                      () => controller.move(addon.key, -1),
                                    ),
                              icon: const Icon(Icons.arrow_upward_rounded),
                            ),
                            IconButton(
                              tooltip: context.t('Move addon down'),
                              onPressed:
                                  index == addons.value!.length - 1 ||
                                      _busy.contains(addon.key)
                                  ? null
                                  : () => _action(
                                      addon,
                                      () => controller.move(addon.key, 1),
                                    ),
                              icon: const Icon(Icons.arrow_downward_rounded),
                            ),
                            IconButton(
                              tooltip: context.t('Uninstall addon'),
                              onPressed: _busy.contains(addon.key)
                                  ? null
                                  : () => _action(
                                      addon,
                                      () => controller.remove(addon.key),
                                    ),
                              icon: const Icon(Icons.delete_outline_rounded),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: AppSpacing.md),
          ],
      ],
    );
  }
}

class _NetworkInstallDialog extends ConsumerStatefulWidget {
  const _NetworkInstallDialog({required this.initialUrl});

  final String initialUrl;

  @override
  ConsumerState<_NetworkInstallDialog> createState() =>
      _NetworkInstallDialogState();
}

class _NetworkInstallDialogState extends ConsumerState<_NetworkInstallDialog> {
  late final TextEditingController _url = TextEditingController(
    text: widget.initialUrl,
  );
  final AddonCancellation _cancellation = AddonCancellation();
  bool _allowLocal = false;
  bool _busy = false;
  NetworkAddon? _preview;
  String? _error;

  @override
  void dispose() {
    _cancellation.cancel();
    _url.dispose();
    super.dispose();
  }

  Future<void> _request(Future<void> Function() run) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await run();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AddonException
              ? error.message
              : 'Could not install the addon.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final UniversalAddons controller = ref.read(
      universalAddonsProvider.notifier,
    );
    final NetworkAddon? preview = _preview;
    return AlertDialog(
      scrollable: true,
      title: Text(context.t('Install from URL')),
      content: SizedBox(
        width: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _url,
              enabled: !_busy,
              autocorrect: false,
              maxLines: 1,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.t('Manifest or Stremio install URL'),
              ),
              onChanged: (_) => setState(() => _preview = null),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _allowLocal,
              title: Text(
                context.t('Allow local network access for this origin'),
              ),
              onChanged: _busy
                  ? null
                  : (bool value) => setState(() {
                      _allowLocal = value;
                      _preview = null;
                    }),
            ),
            if (_error case final String error)
              Text(
                context.t(error),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (preview != null) ...[
              Text(
                preview.manifest.name,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(
                preview.capabilities == null ? 'Stremio' : 'MiruShin Extended',
              ),
              Text(context.t('Code runs on the addon server.')),
              if (preview.manifest.configurationRequired)
                Text(
                  context.t(
                    'Configure this addon and return with the install URL it provides.',
                  ),
                ),
            ],
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.t('Cancel')),
        ),
        if (preview?.manifest.configurationRequired == true)
          FilledButton(
            onPressed: _busy
                ? null
                : () => _request(() async {
                    if (!await launchUrl(
                      preview!.configureUrl,
                      mode: LaunchMode.externalApplication,
                    )) {
                      throw const AddonException(
                        'Could not open addon configuration.',
                      );
                    }
                  }),
            child: Text(context.t('Configure')),
          )
        else
          FilledButton(
            onPressed: _busy
                ? null
                : () => _request(() async {
                    if (preview == null) {
                      final NetworkAddon addon = await controller.inspect(
                        _url.text,
                        allowLocal: _allowLocal,
                        cancellation: _cancellation,
                      );
                      if (mounted) setState(() => _preview = addon);
                    } else {
                      await controller.install(preview);
                      if (context.mounted) Navigator.pop(context);
                    }
                  }),
            child: Text(
              context.t(preview == null ? 'Review addon' : 'Install addon'),
            ),
          ),
      ],
    );
  }
}
