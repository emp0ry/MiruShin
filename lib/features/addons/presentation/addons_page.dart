import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/app_routes.dart';
import '../../../app/deep_links/mirushin_deep_link_service.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../app/theme/app_theme_extension.dart';
import '../../../core/platform/io_compat.dart' if (dart.library.io) 'dart:io';
import '../../../core/platform/legacy_js_names.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../core/widgets/adaptive_page.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../../core/widgets/metadata_chip.dart';
import '../../../core/widgets/neutral_placeholder.dart';
import '../../../core/widgets/page_heading.dart';
import '../../../core/widgets/tv_text_field_focus.dart';
import '../../metadata/application/metadata_content_policy.dart';
import '../application/addon_capabilities.dart';
import '../application/addon_display_priority.dart';
import '../application/legacy_addon_access.dart';
import '../application/legacy_js_addons_provider.dart';
import '../application/universal_addons.dart';
import '../data/addon_transport.dart';
import '../data/legacy_js_addon_clipboard.dart';
import '../data/legacy_js_addon_store.dart';
import '../data/legacy_js_bridge.dart';
import '../domain/legacy_js_models.dart';
import '../protocol/addon_urls.dart';
import '../protocol/torrent_source.dart';
import 'addon_artwork.dart';
import 'addon_catalog_page.dart';
import 'addon_help.dart';
import 'legacy_js_message.dart';
import 'legacy_js_reader_page.dart';
import 'legacy_warning.dart';
import 'legacy_web_setup.dart';

class AddonsPage extends ConsumerStatefulWidget {
  const AddonsPage({super.key});

  @override
  ConsumerState<AddonsPage> createState() => _AddonsPageState();
}

enum _AddonProtocol {
  stremio('Stremio'),
  extended('MiruShin Extended'),
  legacy('Legacy JS');

  const _AddonProtocol(this.label);
  final String label;
}

enum _AddonState {
  enabled('Enabled'),
  disabled('Disabled');

  const _AddonState(this.label);
  final String label;
}

enum _AddonSort {
  priority('Priority'),
  name('Name');

  const _AddonSort(this.label);
  final String label;
}

class _InstalledAddon {
  const _InstalledAddon.network(this.network) : legacy = null;
  const _InstalledAddon.legacy(this.legacy) : network = null;

  final NetworkAddon? network;
  final LegacyJsInstalledAddon? legacy;

  String get id =>
      network == null ? 'legacy:${legacy!.id}' : 'network:${network!.key}';
  String get name => network?.manifest.name ?? legacy!.manifest.sourceName;
  String get description =>
      network?.manifest.description ?? legacy!.manifest.description;
  String get version => network?.manifest.version ?? legacy!.manifest.version;
  String get author => network == null
      ? legacy!.manifest.author.name
      : (network!.rawManifest['author'] is String
            ? network!.rawManifest['author']! as String
            : '');
  bool get enabled => network?.enabled ?? legacy!.enabled;

  _AddonProtocol get protocol {
    if (network == null) return _AddonProtocol.legacy;
    return network!.capabilities == null
        ? _AddonProtocol.stremio
        : _AddonProtocol.extended;
  }

  Set<String> get types =>
      network?.supportedTypes ??
      {
        ...legacyVideoTypes(legacy!.manifest),
        ...legacyReadingTypes(legacy!.manifest),
      };
  Set<AddonCapability> get capabilities =>
      network?.supportedCapabilities ??
      {
        if (legacyVideoTypes(legacy!.manifest).isNotEmpty)
          AddonCapability.video,
        if (legacyReadingTypes(legacy!.manifest).isNotEmpty)
          AddonCapability.reading,
        if (legacy!.manifest.softsub) AddonCapability.subtitles,
      };
}

class _AddonsPageState extends ConsumerState<AddonsPage> {
  final _cancellation = AddonCancellation();
  final _status = <String, String>{};
  final _pending = MiruShinDeepLinkService.instance.pendingAddonInstall;
  List<String> _priority = [];
  final _search = TextEditingController();
  final _expanded = <String>{};
  _AddonProtocol? _protocol;
  _AddonState? _enabled;
  AddonCapability? _capability;
  String? _type;
  _AddonSort _sort = _AddonSort.priority;
  bool _busy = false;
  bool _filters = false;

  @override
  void initState() {
    super.initState();
    _pending.addListener(_showInstallLink);
    _showInstallLink();
    unawaited(_loadPriority());
  }

  Future<void> _loadPriority() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(
        () => _priority = prefs.getStringList(addonDisplayPriorityKey) ?? [],
      );
    }
  }

  void _showInstallLink() {
    if (_pending.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pending.value case final Uri url when mounted) {
        _pending.value = null;
        unawaited(showAddAddonDialog(context, initialUrl: url.toString()));
      }
    });
  }

  @override
  void dispose() {
    _pending.removeListener(_showInstallLink);
    _search.dispose();
    _cancellation.cancel();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        _showSnack(
          context,
          context.t(
            error is AddonException
                ? error.message
                : 'The addon could not be changed.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _refresh(NetworkAddon addon) async {
    String status = 'Connected. Manifest refreshed.';
    bool connected = true;
    try {
      await ref
          .read(universalAddonsProvider.notifier)
          .refresh(addon, _cancellation);
    } on AddonException catch (error) {
      status = error.message;
      connected = false;
    }
    if (mounted) setState(() => _status['network:${addon.key}'] = status);
    return connected;
  }

  Future<void> _updateAll(
    List<NetworkAddon> network,
    bool legacyEnabled,
  ) async {
    if (legacyEnabled) {
      await ref.read(legacyJsAddonsProvider.notifier).updateAll();
    }
    bool failed = false;
    // Reserve request capacity for visible artwork and other surfaces.
    final pending = network.where((addon) => addon.enabled).iterator;
    Future<void> worker() async {
      while (mounted && pending.moveNext()) {
        if (!await _refresh(pending.current)) failed = true;
      }
    }

    await Future.wait([worker(), worker(), worker()]);
    if (mounted) {
      final legacy = ref.read(legacyJsAddonsProvider);
      failed =
          failed ||
          (legacyEnabled &&
              (legacy.error != null ||
                  legacy.installed.any(
                    (addon) => addon.enabled && addon.lastError != null,
                  )));
      _showSnack(
        context,
        context.t(
          failed
              ? 'Some addons could not be updated. Check their status.'
              : 'Addon update finished',
        ),
      );
    }
  }

  Future<void> _move(List<_InstalledAddon> all, int from, int step) async {
    final target = all[from + step];
    final entry = all[from];
    if (entry.network case final NetworkAddon addon) {
      if (target.network != null) {
        await ref.read(universalAddonsProvider.notifier).move(addon.key, step);
      }
    } else if (target.legacy != null) {
      final legacy = ref.read(legacyJsAddonsProvider).installed;
      final old = legacy.indexWhere((addon) => addon.id == entry.legacy!.id);
      final next = legacy.indexWhere((addon) => addon.id == target.legacy!.id);
      await ref.read(legacyJsAddonsProvider.notifier).reorder(old, next);
    }
    final reordered = [...all];
    reordered.insert(from + step, reordered.removeAt(from));
    final ids = reordered.map((addon) => addon.id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(addonDisplayPriorityKey, ids);
    if (!mounted) return;
    ref.invalidate(addonDisplayPriorityProvider);
    setState(() => _priority = ids);
  }

  Future<void> _setEnabled(_InstalledAddon entry, bool enabled) async {
    if (entry.network case final NetworkAddon addon) {
      await ref
          .read(universalAddonsProvider.notifier)
          .setEnabled(addon.key, enabled);
    } else {
      await ref
          .read(legacyJsAddonsProvider.notifier)
          .setEnabled(entry.legacy!.id, enabled);
    }
  }

  Future<void> _remove(_InstalledAddon entry) async {
    if (!await _confirmRemove(context, entry.name) || !mounted) return;
    if (entry.network case final NetworkAddon addon) {
      await ref.read(universalAddonsProvider.notifier).remove(addon.key);
    } else {
      await ref.read(legacyJsAddonsProvider.notifier).remove(entry.legacy!.id);
    }
  }

  List<_InstalledAddon> _ordered(
    List<NetworkAddon> network,
    List<LegacyJsInstalledAddon> legacy,
  ) {
    final byId = {
      for (final addon in network)
        'network:${addon.key}': _InstalledAddon.network(addon),
      for (final addon in legacy)
        'legacy:${addon.id}': _InstalledAddon.legacy(addon),
    };
    return orderAddonEntries(byId, _priority);
  }

  @override
  Widget build(BuildContext context) {
    final legacy = ref.watch(legacyJsAddonsProvider);
    final network = ref.watch(universalAddonsProvider);
    final access = ref.watch(legacyAddonAccessProvider);
    final legacyEnabled = access.value?.enabled == true;
    final storageHint = LegacyJsAddonStore.storageHint(legacy.error);
    final addons = network.value ?? const <NetworkAddon>[];
    final all = _ordered(addons, legacy.installed);
    final query = _search.text.trim().toLowerCase();
    final filtered =
        query.isNotEmpty ||
        _protocol != null ||
        _enabled != null ||
        _capability != null ||
        _type != null ||
        _sort != _AddonSort.priority;
    final visible = all
        .where(
          (entry) =>
              (_protocol == null || entry.protocol == _protocol) &&
              (_enabled == null ||
                  entry.enabled == (_enabled == _AddonState.enabled)) &&
              (_capability == null ||
                  entry.capabilities.contains(_capability)) &&
              (_type == null || entry.types.contains(_type)) &&
              ('${entry.name} ${entry.author} ${entry.description}'
                  .toLowerCase()
                  .contains(query)),
        )
        .toList();
    if (_sort == _AddonSort.name) {
      visible.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    return AdaptivePage(
      child: ListView(
        children: [
          Row(
            children: [
              Expanded(child: PageHeading(context.t('Addons'))),
              FilledButton.icon(
                key: const ValueKey('add-addon'),
                onPressed: _busy ? null : () => showAddAddonDialog(context),
                icon: const Icon(Icons.add_rounded),
                label: Text(
                  context.t(
                    MediaQuery.sizeOf(context).width < 600
                        ? 'Add'
                        : 'Add Addon',
                  ),
                ),
              ),
              PopupMenuButton<VoidCallback>(
                tooltip: context.t('More'),
                onSelected: (action) => action(),
                itemBuilder: (_) => [
                  if (legacyWebAvailable)
                    _pageAction(
                      legacyEnabled && legacyJsConnection().isNotEmpty
                          ? Icons.cloud_done_outlined
                          : Icons.cloud_outlined,
                      'Legacy Web',
                      _busy ? null : () => showLegacyWebSetup(context),
                    ),
                  _pageAction(
                    Icons.travel_explore_rounded,
                    'Sources',
                    () => context.push(AppRoutes.addonsSources),
                  ),
                  _pageAction(
                    Icons.update_rounded,
                    'Update All',
                    _busy ||
                            !(addons.any((addon) => addon.enabled) ||
                                (legacyEnabled &&
                                    legacy.installed.any(
                                      (addon) => addon.enabled,
                                    )))
                        ? null
                        : () => _run(() => _updateAll(addons, legacyEnabled)),
                  ),
                  _pageAction(
                    Icons.file_download_outlined,
                    'Import',
                    _busy
                        ? null
                        : () => _run(() => _importAddons(context, ref)),
                  ),
                  _pageAction(
                    Icons.file_upload_outlined,
                    'Export',
                    _busy || all.isEmpty
                        ? null
                        : () => _run(() => _exportAddons(context, ref)),
                  ),
                  if (legacyAddonBuildAvailable ||
                      (torrentBuildIncluded && !kIsWeb))
                    _pageAction(
                      Icons.settings_outlined,
                      'Addon settings',
                      () => showDialog<void>(
                        context: context,
                        builder: (_) => const _AddonSettings(),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (_busy) const LinearProgressIndicator(),
          if (all.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: TvTextFieldFocus(
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: context.t('Search addons'),
                        prefixIcon: const Icon(Icons.search_rounded),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (filtered)
                  IconButton(
                    tooltip: context.t('Clear search and filters'),
                    onPressed: () => setState(() {
                      _search.clear();
                      _protocol = null;
                      _enabled = null;
                      _capability = null;
                      _type = null;
                      _sort = _AddonSort.priority;
                    }),
                    icon: const Icon(Icons.close_rounded),
                  ),
                IconButton(
                  tooltip: context.t('Filter'),
                  isSelected: _filters,
                  onPressed: () => setState(() => _filters = !_filters),
                  icon: const Icon(Icons.filter_list_rounded),
                ),
              ],
            ),
            if (_filters)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    _filter(
                      'Media type',
                      _type,
                      [...addonVideoTypes, ...addonComicTypes, 'novel'],
                      addonMediaTypeLabel,
                      (value) => setState(() => _type = value),
                    ),
                    _filter(
                      'Capability',
                      _capability,
                      AddonCapability.values,
                      (item) => item.label,
                      (value) => setState(() => _capability = value),
                    ),
                    _filter(
                      'Status',
                      _enabled,
                      _AddonState.values,
                      (item) => item.label,
                      (value) => setState(() => _enabled = value),
                    ),
                    _filter(
                      'Sort',
                      _sort,
                      _AddonSort.values,
                      (item) => item.label,
                      (value) =>
                          setState(() => _sort = value ?? _AddonSort.priority),
                      includeAll: false,
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  for (final protocol in [
                    null,
                    ..._AddonProtocol.values.where(
                      (value) =>
                          value != _AddonProtocol.legacy ||
                          legacyAddonBuildAvailable,
                    ),
                  ])
                    ChoiceChip(
                      label: Text(context.t(protocol?.label ?? 'All')),
                      showCheckmark: false,
                      selected: _protocol == protocol,
                      onSelected: (_) => setState(() => _protocol = protocol),
                    ),
                ],
              ),
            ),
          ],
          if (network.error case final AddonException error)
            ListTile(title: Text(context.l10n.message(error.message))),
          if (storageHint != null)
            ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: Text(context.t(storageHint)),
              trailing: TextButton(
                onPressed: legacy.loading
                    ? null
                    : () => ref.read(legacyJsAddonsProvider.notifier).load(),
                child: Text(context.t('Retry')),
              ),
            ),
          if (legacy.loading || network.isLoading)
            const LinearProgressIndicator()
          else if (visible.isEmpty && storageHint == null)
            NeutralPlaceholder(
              title: context.t(
                all.isEmpty ? 'No addons installed' : 'No matching addons',
              ),
              message: context.t(
                all.isEmpty
                    ? 'Addons connect sources of video and manga. MiruShin does not include any.'
                    : 'Try another search or filter.',
              ),
              icon: Icons.extension_off_outlined,
              action: all.isEmpty ? const AddonHelpButton() : null,
            ),
          for (final entry in visible)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: _card(entry, all, access.value),
            ),
        ],
      ),
    );
  }

  PopupMenuItem<VoidCallback> _pageAction(
    IconData icon,
    String label,
    VoidCallback? action,
  ) => PopupMenuItem(
    value: action,
    enabled: action != null,
    child: Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: AppSpacing.md),
        Flexible(child: Text(context.t(label))),
      ],
    ),
  );

  Widget _filter<T>(
    String label,
    T? selected,
    List<T> choices,
    String Function(T) name,
    ValueChanged<T?> changed, {
    bool includeAll = true,
  }) => Semantics(
    label: context.t(label),
    child: DropdownButton<T>(
      value: selected,
      hint: Text(context.t(label)),
      items: [
        if (includeAll) DropdownMenuItem<T>(child: Text(context.t(label))),
        for (final choice in choices)
          DropdownMenuItem(value: choice, child: Text(context.t(name(choice)))),
      ],
      onChanged: changed,
    ),
  );

  Widget _card(
    _InstalledAddon entry,
    List<_InstalledAddon> all,
    LegacyAddonConsent? access,
  ) {
    final theme = Theme.of(context);
    final network = entry.network;
    final legacyUnavailable =
        entry.legacy != null && access?.allows(entry.legacy!.id) != true;
    final allowReading =
        entry.legacy != null &&
        !legacyUnavailable &&
        canBrowseLegacyJsReader(
          entry.legacy!,
          ref.watch(metadataContentPolicyProvider),
        );
    final status = legacyUnavailable
        ? context.t('Legacy Engine authorization required')
        : _status[entry.id] ?? entry.legacy?.lastError;
    final expanded = _expanded.contains(entry.id);
    final metadata = [
      if (entry.author.isNotEmpty) entry.author,
      if (entry.version.isNotEmpty) entry.version,
      for (final type in entry.types) context.t(addonMediaTypeLabel(type)),
      for (final cap in entry.capabilities) context.t(cap.label),
    ];
    final index = all.indexOf(entry);
    return Card(
      key: ValueKey(entry.id),
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (network != null && (!kIsWeb || network.allowLocal))
                  _GuardedAddonIcon(addon: network)
                else
                  AddonIcon(
                    url: network == null
                        ? entry.legacy!.manifest.iconUrl
                        : webAddonIconUrl(
                            network.rawManifest['logo'],
                            manifestUrl: network.url.toString(),
                          ),
                    manifestUrl: entry.legacy?.manifestUrl,
                    name: entry.name,
                    size: 40,
                  ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Semantics(
                    button: true,
                    expanded: expanded,
                    child: InkWell(
                      borderRadius: AppRadius.all(AppRadius.sm),
                      onTap: () => setState(() {
                        if (!_expanded.add(entry.id)) {
                          _expanded.remove(entry.id);
                        }
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.xs,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.name,
                              style: theme.textTheme.titleMedium,
                              maxLines: expanded ? null : 2,
                              overflow: expanded ? null : TextOverflow.ellipsis,
                            ),
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    '${entry.protocol.label} · #${index + 1}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                                Icon(
                                  expanded
                                      ? Icons.expand_less_rounded
                                      : Icons.expand_more_rounded,
                                  size: 18,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                CompactSwitch(
                  value: entry.enabled,
                  onChanged: _busy || legacyUnavailable
                      ? null
                      : (value) => _run(() => _setEnabled(entry, value)),
                ),
                PopupMenuButton<Future<void> Function()>(
                  enabled: !_busy,
                  tooltip: context.t('Addon actions'),
                  onSelected: (action) => _run(action),
                  itemBuilder: (_) => [
                    if (network != null &&
                        entry.enabled &&
                        (entry.capabilities.contains(AddonCapability.catalog) ||
                            entry.capabilities.contains(
                              AddonCapability.video,
                            ) ||
                            entry.capabilities.contains(
                              AddonCapability.metadata,
                            )))
                      _menu('Browse', () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => AddonCatalogPage(addon: network),
                          ),
                        );
                      }),
                    if (allowReading)
                      _menu(
                        'Browse',
                        () => openLegacyJsReader(context, entry.legacy!),
                      ),
                    if (network?.manifest.configurable == true)
                      _menu('Configure', () => _openAddonConfig(network!)),
                    if (network != null)
                      _menu('Report addon', () => _reportAddon(network)),
                    if (network != null && !network.allowLocal)
                      _menu('Review local network access', () async {
                        await showAddAddonDialog(
                          context,
                          initialUrl: network.url.toString(),
                        );
                      }),
                    if (network?.allowLocal == true)
                      _menu(
                        'Revoke local network access',
                        () => ref
                            .read(universalAddonsProvider.notifier)
                            .revokeLocalAccess(network!.key),
                      ),
                    if (network != null)
                      _menu('Check for updates', () async {
                        await _refresh(network);
                      })
                    else if (!legacyUnavailable && entry.enabled)
                      _menu(
                        'Check for updates',
                        () => ref
                            .read(legacyJsAddonsProvider.notifier)
                            .updateAddon(entry.legacy!.id),
                      ),
                    if (index > 0)
                      _menu('Move addon up', () => _move(all, index, -1)),
                    if (index + 1 < all.length)
                      _menu('Move addon down', () => _move(all, index, 1)),
                    _menu('Remove', () => _remove(entry)),
                  ],
                ),
              ],
            ),
            if (expanded || status != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  top: AppSpacing.sm,
                  end: AppSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (expanded) ...[
                      Text(
                        metadata.join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                      if (entry.description.isNotEmpty)
                        Text(
                          entry.description,
                          maxLines: 8,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                    if (status != null)
                      Text(
                        context.l10n.message(status),
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<Future<void> Function()> _menu(
    String label,
    Future<void> Function() action,
  ) => PopupMenuItem(value: action, child: Text(context.t(label)));
}

class _AddonSettings extends ConsumerWidget {
  const _AddonSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(legacyAddonAccessProvider);
    final installed = ref.watch(legacyJsAddonsProvider);
    final companion = torrentBuildIncluded && !kIsWeb
        ? ref.watch(addonTorrentCompanionProvider).value
        : null;
    return AlertDialog(
      title: Text(context.t('Addon settings')),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (legacyAddonBuildAvailable)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.t('Enable Legacy Engine')),
                subtitle: Text(
                  context.t(
                    legacyWebAvailable
                        ? 'Legacy JS addons run in an isolated browser environment and use your personal Worker.'
                        : 'Legacy JS addons run JavaScript on this device.',
                  ),
                ),
                trailing: CompactSwitch(
                  value: access.value?.enabled == true,
                  onChanged: access.isLoading || installed.loading
                      ? null
                      : (value) async {
                          if (value &&
                              !await confirmLegacyAddon(
                                context,
                                action: 'Enable Legacy Engine',
                              )) {
                            return;
                          }
                          if (!context.mounted) return;
                          try {
                            await ref
                                .read(legacyAddonAccessProvider.notifier)
                                .setEnabled(
                                  value,
                                  acknowledged: installed.installed.map(
                                    (addon) => addon.id,
                                  ),
                                );
                          } on Object {
                            if (context.mounted) {
                              _showSnack(
                                context,
                                context.t(
                                  'Could not save Legacy addon settings.',
                                ),
                              );
                            }
                          }
                        },
                ),
              ),
            if (legacyWebAvailable)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Legacy Web'),
                subtitle: Text(
                  context.t(
                    legacyJsConnection().isEmpty
                        ? 'Not connected'
                        : 'Connected',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLegacyWebSetup(context),
              ),
            if (torrentBuildIncluded && !kIsWeb)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.t('External torrent companion')),
                subtitle: Text(
                  context.t(companion == null ? 'Optional' : 'Configured'),
                ),
                onTap: () => _configureTorrent(context, ref),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.t('Done')),
        ),
      ],
    );
  }
}

Future<void> _openAddonConfig(NetworkAddon addon) async {
  if (!await launchUrl(
    addon.configureUrl,
    mode: LaunchMode.externalApplication,
  )) {
    throw const AddonException('Could not open addon configuration.');
  }
}

Future<void> _reportAddon(NetworkAddon addon) async {
  final subject = Uri.encodeComponent('MiruShin addon report');
  final body = Uri.encodeComponent(
    'Addon origin: ${addon.url.origin}\n\nDescribe the concern: ',
  );
  if (!await launchUrl(
    Uri.parse('mailto:support@emp0ry.com?subject=$subject&body=$body'),
    mode: LaunchMode.externalApplication,
  )) {
    throw const AddonException('Could not open the email app.');
  }
}

Future<void> _configureTorrent(BuildContext context, WidgetRef ref) async {
  String value = '';
  final updated = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.t('External torrent companion')),
      content: TextField(
        onChanged: (text) => value = text.trim(),
        autocorrect: false,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(labelText: context.t('Companion URL')),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.t('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, ''),
          child: Text(context.t('Clear')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, value),
          child: Text(context.t('Save')),
        ),
      ],
    ),
  );
  if (updated == null || !context.mounted) return;
  try {
    if (updated.isNotEmpty) TorrentCompanion(updated);
    await ref.read(addonStorageProvider).writeAddonTorrentCompanion(updated);
    if (context.mounted) ref.invalidate(addonTorrentCompanionProvider);
  } on Object catch (error) {
    if (context.mounted) {
      _showSnack(
        context,
        context.t(
          error is AddonException
              ? error.message
              : 'Could not save torrent settings.',
        ),
      );
    }
  }
}

class _GuardedAddonIcon extends ConsumerStatefulWidget {
  const _GuardedAddonIcon({required this.addon});

  final NetworkAddon addon;

  @override
  ConsumerState<_GuardedAddonIcon> createState() => _GuardedAddonIconState();
}

class _GuardedAddonIconState extends ConsumerState<_GuardedAddonIcon> {
  AddonCancellation? _cancellation;
  Future<Uint8List?>? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_GuardedAddonIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.addon;
    final addon = widget.addon;
    if (old.url != addon.url ||
        old.allowLocal != addon.allowLocal ||
        old.rawManifest['logo'] != addon.rawManifest['logo']) {
      _load();
    }
  }

  void _load() {
    _cancellation?.cancel();
    final addon = widget.addon;
    final logo = addon.rawManifest['logo'];
    final uri = logo is String ? Uri.tryParse(logo) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasFragment ||
        uri.origin != addon.url.origin) {
      _image = null;
      return;
    }
    final cancellation = _cancellation = AddonCancellation();
    _image = ref
        .read(addonProtocolProvider)
        .transport
        .image(
          uri,
          allowLocal: addon.permitsLocal(uri),
          cancellation: cancellation,
        )
        .then<Uint8List?>((bytes) => bytes, onError: (Object _) => null);
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _image,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null) return const AddonIcon(url: '', size: 40);
      return ClipRRect(
        borderRadius: AppRadius.all(AppRadius.md),
        child: Image.memory(bytes, width: 40, height: 40, fit: BoxFit.cover),
      );
    },
  );
}

Future<bool> _confirmRemove(BuildContext context, String name) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) {
      return AlertDialog(
        title: Text(context.t('Remove Addon')),
        content: Text(
          context.tf('Remove {name} from installed addons?', <String, Object?>{
            'name': name,
          }),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.t('Remove')),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}

const XTypeGroup _addonsJsonTypeGroup = XTypeGroup(
  label: 'JSON',
  extensions: <String>['json'],
  mimeTypes: <String>['application/json'],
  uniformTypeIdentifiers: <String>['public.json'],
);

bool _portableNetworkUrl(Uri url) =>
    url.scheme == 'https' &&
    !isLocalAddonHost(url.host) &&
    !url.hasQuery &&
    url.path == '/manifest.json';

Future<bool> _confirmAddonExport(
  BuildContext context, {
  required int excluded,
  required bool includesLegacy,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.t('Export Addons')),
        content: Text(
          [
            if (excluded > 0)
              context.tf(
                '{count} configured or local addon addresses will be left out of the export.',
                {'count': excluded},
              ),
            if (includesLegacy)
              context.t(
                'Legacy addon exports can contain scripts and configuration. Share the file only with people you trust.',
              ),
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.t('Export')),
          ),
        ],
      ),
    ) ??
    false;

Future<void> _exportAddons(BuildContext context, WidgetRef ref) async {
  final Rect shareOrigin = _computeShareOrigin(context);
  try {
    final network = await ref.read(universalAddonsProvider.future);
    if (!context.mounted) return;
    final included = network
        .where((addon) => !addon.allowLocal && _portableNetworkUrl(addon.url))
        .toList();
    final excluded = network.length - included.length;
    final includesLegacy = ref
        .read(legacyJsAddonsProvider)
        .installed
        .isNotEmpty;
    if ((excluded > 0 || includesLegacy) &&
        !await _confirmAddonExport(
          context,
          excluded: excluded,
          includesLegacy: includesLegacy,
        )) {
      return;
    }
    if (!context.mounted) return;
    final legacy = includesLegacy
        ? jsonDecode(
                await ref
                    .read(legacyJsAddonsProvider.notifier)
                    .exportInstalledJson(),
              )
              as Map<String, Object?>
        : <String, Object?>{
            'version': 1,
            'format': LegacyJsNames.exportFormat,
            'addons': [],
          };
    // Keep the existing Legacy JS document shape so older clients can still read it.
    final raw = const JsonEncoder.withIndent('  ').convert({
      ...legacy,
      'networkAddons': [
        for (final addon in included)
          {'url': addon.url.toString(), 'enabled': addon.enabled},
      ],
      'excludedNetworkAddons': excluded,
    });
    if (!context.mounted) return;
    final String filename = 'mirushin_addons_${_fileStamp()}.json';
    final String? savedPath = await _saveAddonJson(
      Uint8List.fromList(utf8.encode(raw)),
      filename,
      shareOrigin,
    );
    if (!context.mounted) return;
    if (savedPath == null) {
      _showSnack(context, context.t('Export cancelled'));
    } else if (savedPath.isEmpty) {
      _showSnack(context, context.t('Addon export shared'));
    } else {
      _showSnack(
        context,
        context.tf('Addons exported to: {path}', <String, Object?>{
          'path': savedPath,
        }),
      );
    }
  } on Object catch (error) {
    if (context.mounted) {
      _showSnack(
        context,
        context.tf('Addon export failed: {error}', <String, Object?>{
          'error': error,
        }),
      );
    }
  }
}

Future<void> _importAddons(BuildContext context, WidgetRef ref) async {
  try {
    final String raw;
    if (_useTvFileFallback) {
      // Android TV has no Storage Access Framework picker, so read the newest
      // exported file from the app's own exports folder instead.
      final File? file = await _newestTvAddonExport();
      if (file == null) {
        if (context.mounted) {
          _showSnack(
            context,
            context.t(
              'No addon file found. Export first, or copy a .json into the app exports folder.',
            ),
          );
        }
        return;
      }
      raw = await file.readAsString();
    } else {
      final XFile? file = await openFile(
        acceptedTypeGroups: const <XTypeGroup>[_addonsJsonTypeGroup],
      );
      if (file == null) {
        if (context.mounted) _showSnack(context, context.t('Import cancelled'));
        return;
      }
      raw = await file.readAsString();
    }
    if (!context.mounted) return;
    final document = jsonDecode(raw);
    final network = document is Map ? document['networkAddons'] : null;
    final legacy =
        document is! Map ||
        network == null ||
        (document['addons'] is List && (document['addons'] as List).isNotEmpty);
    if (legacyWebAvailable && legacy && legacyJsConnection().isEmpty) {
      await showLegacyWebSetup(context);
      if (!context.mounted || legacyJsConnection().isEmpty) return;
    }
    var imported = 0;
    String? failureHint;
    var failed = 0;
    if (legacy &&
        legacyAddonBuildAvailable &&
        await confirmLegacyAddon(context, action: 'Import Legacy addons')) {
      if (!context.mounted) return;
      final result = await ref
          .read(legacyJsAddonsProvider.notifier)
          .importInstalledJson(raw);
      if (!context.mounted) return;
      if (result.addonIds.isNotEmpty) {
        await ref
            .read(legacyAddonAccessProvider.notifier)
            .acknowledge(result.addonIds);
      }
      imported += result.installed;
      failed += result.failed;
      failureHint = result.failureHint;
    }
    if (network is List) {
      for (final entry in network.take(50)) {
        if (!context.mounted) return;
        final url = entry is Map ? entry['url'] : null;
        final uri = url is String ? Uri.tryParse(url) : null;
        if (uri == null ||
            !_portableNetworkUrl(uri) ||
            uri.hasFragment ||
            uri.authority.contains('@')) {
          failed++;
          continue;
        }
        final installed = await showAddAddonDialog(
          context,
          initialUrl: uri.toString(),
          enabledOnInstall: (entry as Map)['enabled'] != false,
        );
        if (installed == null) {
          failed++;
        } else {
          imported++;
        }
      }
    }
    if (!context.mounted) return;
    final message = failed == 0
        ? context.tf('Imported {count} addons', {'count': imported})
        : context.tf('Imported {count} addons, {failed} failed', {
            'count': imported,
            'failed': failed,
          });
    _showSnack(
      context,
      failureHint == null ? message : '$message. ${context.t(failureHint)}',
    );
  } on Object catch (error) {
    if (context.mounted) {
      final storage = LegacyJsAddonStore.storageHint(error);
      _showSnack(
        context,
        context.tf('Addon import failed: {error}', <String, Object?>{
          'error': storage == null ? error : context.t(storage),
        }),
      );
    }
  }
}

// Android TV cannot open the Storage Access Framework file picker, so both
// import and export fall back to a fixed, permission-free folder in the app's
// external storage that the user can reach with a file manager or adb.
bool get _useTvFileFallback =>
    !kIsWeb && Platform.isAndroid && TvPlatform.isAndroidTv;

// Returns the path of the app's TV exports folder (created on demand), or null
// if external storage is unavailable. Uses `dynamic` because path_provider
// returns a dart:io Directory which doesn't unify with the conditional io
// shim used for web builds.
Future<String?> _tvFallbackDirPath() async {
  final dynamic base = await getExternalStorageDirectory();
  if (base == null) return null;
  final String dirPath = p.join(base.path as String, 'exports');
  final Directory dir = Directory(dirPath);
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dirPath;
}

Future<File?> _newestTvAddonExport() async {
  final String? dirPath = await _tvFallbackDirPath();
  if (dirPath == null) return null;
  final List<File> candidates = <File>[
    await for (final FileSystemEntity entity in Directory(dirPath).list())
      if (entity is File &&
          p
              .basename(entity.path)
              .toLowerCase()
              .startsWith('mirushin_addons_') &&
          p.basename(entity.path).toLowerCase().endsWith('.json'))
        entity,
  ];
  if (candidates.isEmpty) return null;
  // Export filenames embed a sortable yyyyMMdd_HHmmss stamp, so the
  // lexicographically last name is the most recent export.
  candidates.sort((File a, File b) => b.path.compareTo(a.path));
  return candidates.first;
}

Future<String?> _saveAddonJson(
  Uint8List bytes,
  String filename,
  Rect shareOrigin,
) async {
  if (!kIsWeb && Platform.isIOS) {
    final dynamic tempDir = await getTemporaryDirectory();
    final String tempPath = p.join(tempDir.path, filename);
    await File(tempPath).writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[XFile(tempPath, mimeType: 'application/json')],
        sharePositionOrigin: shareOrigin,
      ),
    );
    return '';
  }

  if (_useTvFileFallback) {
    // Android TV has no SAF "save" picker; write into the app's exports folder
    // and surface the path so the file can be retrieved (file manager / adb).
    final String? dirPath = await _tvFallbackDirPath();
    if (dirPath == null) return null;
    final String path = p.join(dirPath, filename);
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  if (!kIsWeb && Platform.isAndroid) {
    return FlutterFileDialog.saveFile(
      params: SaveFileDialogParams(
        data: bytes,
        fileName: filename,
        mimeTypesFilter: const <String>['application/json'],
      ),
    );
  }

  final FileSaveLocation? location = await getSaveLocation(
    suggestedName: filename,
    acceptedTypeGroups: const <XTypeGroup>[_addonsJsonTypeGroup],
  );
  if (location == null) return null;
  if (kIsWeb) {
    await XFile.fromData(
      bytes,
      name: filename,
      mimeType: 'application/json',
    ).saveTo(location.path);
    return filename;
  }
  await File(location.path).writeAsBytes(bytes, flush: true);
  return location.path;
}

Rect _computeShareOrigin(BuildContext context) {
  try {
    final RenderBox? overlay =
        Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    final RenderBox? box = overlay ?? context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      return box.localToGlobal(Offset.zero) & box.size;
    }
  } on Object {
    return const Rect.fromLTWH(0, 0, 1, 1);
  }
  return const Rect.fromLTWH(0, 0, 1, 1);
}

String _fileStamp() {
  final DateTime now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}_'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}

Future<String?> showAddAddonDialog(
  BuildContext context, {
  String initialUrl = '',
  bool? enabledOnInstall,
  bool legacyFormat = false,
}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _AddAddonDialog(
      initialUrl: initialUrl,
      enabledOnInstall: enabledOnInstall,
      legacyFormat: legacyFormat,
    ),
  );
  if (name != null && context.mounted) {
    _showSnack(context, context.tf('{name} installed', {'name': name}));
  }
  return name;
}

class _AddAddonDialog extends ConsumerStatefulWidget {
  const _AddAddonDialog({
    required this.initialUrl,
    this.enabledOnInstall,
    required this.legacyFormat,
  });

  final String initialUrl;
  final bool? enabledOnInstall;
  final bool legacyFormat;

  @override
  ConsumerState<_AddAddonDialog> createState() => _AddAddonDialogState();
}

class _AddAddonDialogState extends ConsumerState<_AddAddonDialog> {
  late final _controller = TextEditingController(text: widget.initialUrl);
  final _cancellation = AddonCancellation();
  LegacyJsAddonPreview? _preview;
  NetworkAddon? _network;
  late bool _manualLegacy = widget.legacyFormat;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    ClipboardEvents.instance?.registerPasteEventListener(_onWebPaste);
  }

  @override
  void dispose() {
    _cancellation.cancel();
    ClipboardEvents.instance?.unregisterPasteEventListener(_onWebPaste);
    _controller.dispose();
    super.dispose();
  }

  void _onWebPaste(ClipboardReadEvent event) {
    if (_loading || ModalRoute.of(context)?.isCurrent != true) return;
    final Future<ClipboardReader> reader = event.getClipboardReader();
    unawaited(
      _readPaste(
        () async => ref.read(legacyJsAddonClipboardProvider).read(await reader),
        replaceText: false,
      ),
    );
  }

  Future<void> _pasteFromClipboard({bool replaceText = true}) {
    return _readPaste(
      ref.read(legacyJsAddonClipboardProvider).readSystemClipboard,
      replaceText: replaceText,
    );
  }

  Future<void> _readPaste(
    Future<LegacyJsAddonClipboardContent> Function() read, {
    required bool replaceText,
  }) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final LegacyJsAddonClipboardContent content = await read();
      final LegacyJsLocalAddonFiles? localFiles = content.localFiles;
      if (localFiles != null) {
        if (!legacyAddonBuildAvailable) {
          throw const LegacyJsAddonException(
            'Legacy JS is unavailable in this build.',
          );
        }
        if (!await _ensureConnection()) return;
        final LegacyJsAddonPreview? result = await ref
            .read(legacyJsAddonsProvider.notifier)
            .previewFromLocalFiles(localFiles);
        if (!mounted) return;
        setState(() {
          _network = null;
          _preview = result;
          _error = result == null
              ? ref.read(legacyJsAddonsProvider).error ??
                    context.t('Could not preview addon.')
              : null;
        });
        return;
      }
      final String text = replaceText ? content.text.trim() : content.text;
      if (text.isEmpty || !mounted) return;
      _insertClipboardText(text, replaceText: replaceText);
      setState(_clearPreview);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _preview = null;
        _error = error is LegacyJsAddonException
            ? error.message
            : error.toString();
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  void _insertClipboardText(String text, {required bool replaceText}) {
    if (replaceText) {
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      return;
    }
    final TextEditingValue current = _controller.value;
    final TextSelection selection = current.selection.isValid
        ? current.selection
        : TextSelection.collapsed(offset: current.text.length);
    final int start = selection.start.clamp(0, current.text.length);
    final int end = selection.end.clamp(start, current.text.length);
    final String updated = current.text.replaceRange(start, end, text);
    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  Widget _buildContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    void paste() {
      editableTextState.hideToolbar();
      unawaited(_pasteFromClipboard(replaceText: false));
    }

    final List<ContextMenuButtonItem> items = editableTextState
        .contextMenuButtonItems
        .map(
          (ContextMenuButtonItem item) =>
              item.type == ContextMenuButtonType.paste
              ? item.copyWith(onPressed: paste)
              : item,
        )
        .toList(growable: true);
    if (!items.any(
      (ContextMenuButtonItem item) => item.type == ContextMenuButtonType.paste,
    )) {
      final int afterCopy = items.lastIndexWhere(
        (ContextMenuButtonItem item) =>
            item.type == ContextMenuButtonType.cut ||
            item.type == ContextMenuButtonType.copy,
      );
      items.insert(
        afterCopy + 1,
        ContextMenuButtonItem(
          onPressed: paste,
          type: ContextMenuButtonType.paste,
        ),
      );
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editableTextState.contextMenuAnchors,
      buttonItems: items,
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return AlertDialog(
      backgroundColor: palette.surfaceColor,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.all(AppRadius.xl),
        side: BorderSide(color: palette.borderColor),
      ),
      scrollable: true,
      title: Text(context.t('Add Addon')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TvTextFieldFocus(
                child: Actions(
                  actions: <Type, Action<Intent>>{
                    if (!kIsWeb)
                      PasteTextIntent: CallbackAction<PasteTextIntent>(
                        onInvoke: (PasteTextIntent intent) {
                          unawaited(_pasteFromClipboard(replaceText: false));
                          return null;
                        },
                      ),
                  },
                  child: TextField(
                    controller: _controller,
                    autofocus: true,
                    keyboardType: TextInputType.url,
                    contextMenuBuilder: _buildContextMenu,
                    decoration: InputDecoration(
                      labelText: context.t('Manifest URL or addon ID'),
                      hintText: 'https://example.com/manifest.json',
                      prefixIcon: const Icon(Icons.link_rounded),
                      suffixIcon: IconButton(
                        tooltip: context.t('Paste'),
                        icon: const Icon(Icons.content_paste_rounded),
                        onPressed: _loading ? null : _pasteFromClipboard,
                      ),
                    ),
                    enabled: !_loading,
                    onChanged: (_) => setState(_clearPreview),
                    onSubmitted: (_) => _loading ? null : _previewUrl(),
                  ),
                ),
              ),
              if (legacyAddonBuildAvailable &&
                  _network == null &&
                  _preview == null &&
                  isStremioInstallInput(_controller.text) &&
                  !(_controller.text.trim().toLowerCase().startsWith(
                    'stremio://',
                  )))
                CompactSwitchTile(
                  value: _manualLegacy,
                  title: Text(context.t('Use Legacy JS format')),
                  onChanged: _loading
                      ? null
                      : (value) => setState(() {
                          _clearPreview();
                          _manualLegacy = value;
                        }),
                ),
              if (_network case final NetworkAddon addon) ...[
                const SizedBox(height: AppSpacing.md),
                _NetworkPreview(addon: addon),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  legacyJsMessage(context, _error!),
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(color: AppColors.danger),
                ),
              ],
              if (_preview != null) ...<Widget>[
                const SizedBox(height: AppSpacing.lg),
                _PreviewCard(preview: _preview!),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _loading
              ? null
              : () {
                  ref.read(legacyJsAddonsProvider.notifier).clearPreview();
                  Navigator.of(context).pop();
                },
          child: Text(context.t('Cancel')),
        ),
        if (_preview == null && _network == null)
          FilledButton.icon(
            onPressed: _loading ? null : _previewUrl,
            icon: _loading
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.manage_search_rounded),
            label: Text(context.t('Preview')),
          )
        else
          FilledButton.icon(
            onPressed: _loading ? null : _install,
            icon: _loading
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add_rounded),
            label: Text(
              context.t(
                _network?.manifest.configurationRequired == true
                    ? 'Configure'
                    : 'Add',
              ),
            ),
          ),
      ],
    );
  }

  void _clearPreview() {
    _network = null;
    _preview = null;
    _error = null;
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await action();
    } on AddonException catch (error) {
      if (mounted) setState(() => _error = context.l10n.message(error.message));
    } on Object {
      if (mounted) {
        setState(() => _error = context.t('Could not install the addon.'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _ensureConnection() async {
    if (!kIsWeb) return true;
    if (!mounted) return false;
    if (legacyJsConnection().isEmpty) await showLegacyWebSetup(context);
    return mounted && legacyJsConnection().isNotEmpty;
  }

  Future<void> _previewUrl() => _run(() async {
    final input = _controller.text.trim();
    setState(_clearPreview);
    if (input.isEmpty) throw const AddonException('Enter an addon URL or ID.');
    if (!_manualLegacy && isStremioInstallInput(input)) {
      if (!addonTransportAvailable) {
        throw const AddonException(
          'Open MiruShin on HTTPS or localhost to use web addons.',
        );
      }
      final url = addonManifestUri(input);
      final controller = ref.read(universalAddonsProvider.notifier);
      Future<NetworkAddon> inspect(bool allowLocal) => controller.inspect(
        input,
        allowLocal: allowLocal,
        cancellation: _cancellation,
      );

      final NetworkAddon addon;
      try {
        addon = await inspect(false);
      } on AddonLocalPermissionRequired {
        if (!mounted || !await _confirmLocalAccess(context, url)) return;
        if (!mounted) return;
        final local = await inspect(true);
        if (mounted) setState(() => _network = local);
        return;
      }
      if (mounted) setState(() => _network = addon);
      return;
    }
    if (!legacyAddonBuildAvailable) {
      throw const AddonException(
        kIsWeb
            ? 'Legacy JS is unavailable in this build.'
            : 'Enter the addon URL ending in /manifest.json.',
      );
    }
    if (!await _ensureConnection()) return;
    final result = await ref
        .read(legacyJsAddonsProvider.notifier)
        .previewFromUrl(input);
    if (mounted) {
      setState(() {
        _preview = result;
        _error = result == null
            ? ref.read(legacyJsAddonsProvider).error ??
                  context.t('Could not preview addon.')
            : null;
      });
    }
  });

  Future<void> _install() => _run(() async {
    if (_network case final NetworkAddon addon) {
      if (addon.manifest.configurationRequired) {
        await _openAddonConfig(addon);
        return;
      }
      await ref
          .read(universalAddonsProvider.notifier)
          .install(addon, restoreEnabled: widget.enabledOnInstall);
      if (mounted) Navigator.of(context).pop(addon.manifest.name);
      return;
    }
    final current = _preview;
    if (!legacyAddonBuildAvailable ||
        current == null ||
        !await confirmLegacyAddon(context, action: 'Install Legacy addon') ||
        !mounted) {
      return;
    }
    final installed = await ref
        .read(legacyJsAddonsProvider.notifier)
        .installPreview(current, acknowledged: true);
    if (!mounted) return;
    if (installed != null) {
      Navigator.of(context).pop(installed.manifest.sourceName);
    } else {
      setState(
        () => _error =
            ref.read(legacyJsAddonsProvider).error ??
            context.t('Could not install addon.'),
      );
    }
  });
}

Future<bool> _confirmLocalAccess(BuildContext context, Uri url) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.t('Local Network Access')),
        content: Text(
          '${context.t('This addon is hosted on your device or local network. Allow MiruShin to connect to this address?')}\n\n${url.origin}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.t('Allow')),
          ),
        ],
      ),
    ) ??
    false;

class _NetworkPreview extends StatelessWidget {
  const _NetworkPreview({required this.addon});
  final NetworkAddon addon;

  @override
  Widget build(BuildContext context) {
    final entry = _InstalledAddon.network(addon);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(entry.name, style: Theme.of(context).textTheme.titleMedium),
        Text(
          [
            entry.protocol.label,
            entry.version,
            if (addon.manifest.adult) '18+',
            if (addon.manifest.p2p) 'P2P',
            for (final type in entry.types)
              context.t(addonMediaTypeLabel(type)),
            for (final capability in entry.capabilities)
              context.t(capability.label),
          ].where((value) => value.isNotEmpty).join(' · '),
        ),
        if (entry.description.isNotEmpty) Text(entry.description),
        const SizedBox(height: AppSpacing.sm),
        Text(context.t('Code runs on the addon server.')),
        if (addon.allowLocal)
          Text(context.t('Local network access authorized for this origin.')),
        if (addon.manifest.configurationRequired)
          Text(
            context.t(
              'Configure this addon and return with the install URL it provides.',
            ),
          ),
      ],
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.preview});

  final LegacyJsAddonPreview preview;

  @override
  Widget build(BuildContext context) {
    final LegacyJsAddonManifest manifest = preview.manifest;
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: palette.surfaceSoftColor.withValues(alpha: 0.72),
        borderRadius: AppRadius.all(AppRadius.lg),
        border: Border.all(color: palette.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              AddonIcon(
                url: manifest.iconUrl,
                manifestUrl: preview.manifestUrl,
                name: manifest.sourceName,
                size: 56,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      manifest.sourceName,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    if (manifest.author.name.isNotEmpty)
                      Row(
                        children: <Widget>[
                          AddonIcon(
                            url: manifest.author.iconUrl,
                            manifestUrl: preview.manifestUrl,
                            name: manifest.author.name,
                            size: 22,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              '${context.t('by')} ${manifest.author.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (manifest.description.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            Text(manifest.description),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              if (manifest.type.isNotEmpty) MetadataChip(label: manifest.type),
              if (manifest.streamType.isNotEmpty)
                MetadataChip(label: manifest.streamType),
              if (manifest.quality.isNotEmpty)
                MetadataChip(label: manifest.quality),
              if (manifest.language.isNotEmpty)
                MetadataChip(label: manifest.language.toUpperCase()),
              if (manifest.version.isNotEmpty)
                MetadataChip(label: 'v${manifest.version}'),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(context.t('Legacy JS addons run JavaScript on this device.')),
        ],
      ),
    );
  }
}

void _showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
